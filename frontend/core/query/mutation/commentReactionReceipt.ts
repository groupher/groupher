import type { QueryClient } from '@tanstack/react-query'

import {
  CONFIRMED_COMMENT_RECEIPT_MAX_REFS,
  CONFIRMED_WRITE_RECEIPT_TTL_MS,
} from '~/constant/cache'
import {
  mergeCommentViewerState,
  type TCommentViewerState,
  type TCommentViewerStates,
} from '~/lib/commentViewerState'
import { viewerQueryKeys } from '~/query/key'
import type { TComment } from '~/spec'

import {
  clearSessionReceipts,
  listSessionReceipts,
  readSessionReceipt,
  removeSessionReceipt,
  writeSessionReceipt,
} from '../sessionReceiptStorage'

const RECEIPT_VERSION = 5
const storagePrefix = 'groupher:comment-reaction-receipt:'

export type TCommentReactionReceipt = {
  schemaVersion: 5
  commandId: string
  accountScope: string
  articleKey: string
  commentRef: string
  viewerState: TCommentViewerState
  confirmedAt: number
  expiresAt: number
}

type TCommentReactionConfirmation = Pick<
  TCommentReactionReceipt,
  'commandId' | 'accountScope' | 'articleKey' | 'commentRef' | 'viewerState'
>

const storageKey = (accountScope: string, articleKey: string, commentRef: string): string =>
  `${storagePrefix}${accountScope}:${articleKey}:${commentRef}`

const validReceipt = (receipt: TCommentReactionReceipt): boolean =>
  Boolean(receipt.accountScope && receipt.articleKey && receipt.commentRef && receipt.viewerState)

/** Stores the latest account-scoped private Fact and its paired published observations. */
export const writeCommentReactionReceipt = (confirmation: TCommentReactionConfirmation): void => {
  const { accountScope, articleKey, commentRef } = confirmation
  const existing = readCommentReactionReceipt(accountScope, articleKey, commentRef)
  if ((existing?.viewerState.observedAt || 0) > (confirmation.viewerState.observedAt || 0)) return
  const confirmedAt = Math.max(
    Date.now(),
    confirmation.viewerState.observedAt || 0,
    (existing?.confirmedAt || 0) + 1,
  )
  const receipt: TCommentReactionReceipt = {
    schemaVersion: RECEIPT_VERSION,
    commandId: confirmation.commandId,
    accountScope,
    articleKey,
    commentRef,
    viewerState: {
      ...confirmation.viewerState,
      observedAt: confirmation.viewerState.observedAt || confirmedAt,
    },
    confirmedAt,
    expiresAt: confirmedAt + CONFIRMED_WRITE_RECEIPT_TTL_MS,
  }

  const articlePrefix = `${storagePrefix}${accountScope}:${articleKey}:`
  const receipts = listSessionReceipts(
    articlePrefix,
    RECEIPT_VERSION,
    (item: TCommentReactionReceipt) =>
      validReceipt(item) && item.accountScope === accountScope && item.articleKey === articleKey,
  )
  writeSessionReceipt(storageKey(accountScope, articleKey, commentRef), receipt)
  const staleReceipts = receipts
    .filter((entry) => entry.key !== storageKey(accountScope, articleKey, commentRef))
    .sort((left, right) => right.receipt.confirmedAt - left.receipt.confirmedAt)
    .slice(CONFIRMED_COMMENT_RECEIPT_MAX_REFS - 1)
  for (const entry of staleReceipts) removeSessionReceipt(entry.key)
}

/** Reads one valid account-scoped Comment reaction confirmation. */
export const readCommentReactionReceipt = (
  accountScope: string | null,
  articleKey: string,
  commentRef: string,
): TCommentReactionReceipt | null => {
  if (!accountScope) return null
  return readSessionReceipt(
    storageKey(accountScope, articleKey, commentRef),
    RECEIPT_VERSION,
    (receipt: TCommentReactionReceipt) =>
      validReceipt(receipt) &&
      receipt.accountScope === accountScope &&
      receipt.articleKey === articleKey &&
      receipt.commentRef === commentRef,
  )
}

/** Selects the same account-scoped private observation for rendering and toggle commands. */
export const readLatestCommentViewerState = (
  queryClient: QueryClient,
  accountScope: string | null,
  articleKey: string,
  commentRef: string,
): TCommentViewerState | undefined => {
  if (!accountScope) return undefined
  const states = queryClient.getQueriesData<TCommentViewerStates>({
    queryKey: viewerQueryKeys.commentStatePrefix(accountScope, articleKey),
  })
  return states
    .flatMap(([, batch]) => (batch?.[commentRef] ? [batch[commentRef]] : []))
    .sort((a, b) => (b.observedAt || 0) - (a.observedAt || 0))[0]
}

/** Resolves a toggle from the newest viewer batch or a later confirmed receipt. */
export const readCommentReactionState = (
  queryClient: QueryClient,
  accountScope: string | null,
  articleKey: string,
  commentRef: string,
): TCommentViewerState | undefined => {
  const state = readLatestCommentViewerState(queryClient, accountScope, articleKey, commentRef)
  const receipt = readCommentReactionReceipt(accountScope, articleKey, commentRef)
  return receipt && (state?.observedAt || 0) < receipt.confirmedAt ? receipt.viewerState : state
}

/** Lists bounded Comment reaction confirmations for one Article and account. */
export const readCommentReactionReceipts = (
  accountScope: string | null,
  articleKey: string,
): TCommentReactionReceipt[] => {
  if (!accountScope) return []
  return listSessionReceipts(
    `${storagePrefix}${accountScope}:${articleKey}:`,
    RECEIPT_VERSION,
    (receipt: TCommentReactionReceipt) =>
      validReceipt(receipt) &&
      receipt.accountScope === accountScope &&
      receipt.articleKey === articleKey,
  ).map(({ receipt }) => receipt)
}

/** Applies the private confirmed state only while rendering a Comment. */
export const overlayCommentReactionReceipt = (
  comment: TComment,
  receipt: TCommentReactionReceipt,
): TComment => mergeCommentViewerState(comment, { [String(comment.innerId)]: receipt.viewerState })

/** Clears every Comment reaction confirmation owned by one account. */
export const clearCommentReactionReceipts = (accountScope: string | null): void => {
  if (accountScope) clearSessionReceipts(`${storagePrefix}${accountScope}:`)
}

/** Removes one Comment reaction slot after its private read catches up. */
export const clearCommentReactionReceipt = (
  accountScope: string | null,
  articleKey: string,
  commentRef: string,
): void => {
  if (accountScope) removeSessionReceipt(storageKey(accountScope, articleKey, commentRef))
}
