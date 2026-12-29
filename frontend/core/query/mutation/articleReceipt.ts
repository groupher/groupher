/**
 * Keeps the latest confirmed private upvote state until a newer private read arrives.
 *
 * Confirmed command -> account-scoped receipt -> private state reconciliation
 */
import { CONFIRMED_WRITE_RECEIPT_TTL_MS } from '~/constant/cache'
import type { TArticleViewerState } from '~/spec'

import {
  clearSessionReceipts,
  listSessionReceipts,
  readSessionReceipt,
  removeSessionReceipt,
  writeSessionReceipt,
} from '../sessionReceiptStorage'

const RECEIPT_VERSION = 6
const storagePrefix = 'groupher:article-upvote-receipt:'

type TArticleReceiptViewerState = {
  viewerHasUpvoted: boolean
}

export type TArticleUpvoteReceipt = {
  schemaVersion: 6
  commandId: string
  accountScope: string
  entityKey: string
  interactionRevision: number
  publishedUpvotesCount: number
  publishedViewerHasUpvoted: boolean
  observedAt: number
  viewerState: TArticleReceiptViewerState
  confirmedAt: number
  expiresAt: number
}

type TArticleUpvoteConfirmation = Pick<
  TArticleUpvoteReceipt,
  | 'commandId'
  | 'accountScope'
  | 'entityKey'
  | 'interactionRevision'
  | 'publishedUpvotesCount'
  | 'publishedViewerHasUpvoted'
  | 'observedAt'
> &
  TArticleReceiptViewerState

const storageKey = (accountScope: string, entityKey: string): string =>
  `${storagePrefix}${accountScope}:${entityKey}`

const validReceipt = (receipt: TArticleUpvoteReceipt): boolean =>
  Boolean(
    receipt.accountScope &&
    receipt.entityKey &&
    receipt.viewerState &&
    Number.isFinite(receipt.observedAt),
  )

/** Reads one account/path-scoped confirmation and removes invalid or expired storage. */
export const readArticleUpvoteReceipt = (
  accountScope: string | null,
  entityKey: string,
): TArticleUpvoteReceipt | null => {
  if (!accountScope) return null
  return readSessionReceipt(
    storageKey(accountScope, entityKey),
    RECEIPT_VERSION,
    (receipt: TArticleUpvoteReceipt) =>
      validReceipt(receipt) &&
      receipt.accountScope === accountScope &&
      receipt.entityKey === entityKey,
  )
}

/** Writes the latest confirmed private state without replacing a newer receipt revision. */
export const writeArticleUpvoteReceipt = (confirmation: TArticleUpvoteConfirmation): void => {
  const { accountScope, entityKey, viewerHasUpvoted, ...snapshot } = confirmation
  const existing = readArticleUpvoteReceipt(accountScope, entityKey)
  if (existing && existing.observedAt > confirmation.observedAt) return

  const confirmedAt = Date.now()
  const receipt: TArticleUpvoteReceipt = {
    ...snapshot,
    schemaVersion: RECEIPT_VERSION,
    accountScope,
    entityKey,
    viewerState: { viewerHasUpvoted },
    confirmedAt,
    expiresAt: confirmedAt + CONFIRMED_WRITE_RECEIPT_TTL_MS,
  }

  listSessionReceipts(storagePrefix, RECEIPT_VERSION, validReceipt)
  writeSessionReceipt(storageKey(accountScope, entityKey), receipt)
}

/** Removes one confirmation after public and private projections have caught up. */
export const clearArticleUpvoteReceipt = (accountScope: string | null, entityKey: string): void => {
  if (accountScope) removeSessionReceipt(storageKey(accountScope, entityKey))
}

/** Clears every Article upvote confirmation at an account/session boundary. */
export const clearArticleUpvoteReceipts = (accountScope: string | null): void => {
  if (accountScope) clearSessionReceipts(`${storagePrefix}${accountScope}:`)
}

/** Public revision changes alone do not supersede a private confirmation. */
export const isArticleUpvoteReceiptNewer = (
  viewerState: TArticleViewerState | null | undefined,
  receipt: TArticleUpvoteReceipt | null,
): boolean => Boolean(receipt && (viewerState?.observedAt ?? 0) < receipt.observedAt)

/** Applies the latest private state while retaining a newer coherent public snapshot. */
export const overlayArticleUpvoteReceiptOnViewerState = (
  viewerState: TArticleViewerState,
  receipt: TArticleUpvoteReceipt | null,
): TArticleViewerState => {
  if (!receipt || !isArticleUpvoteReceiptNewer(viewerState, receipt)) return viewerState
  const paired =
    (viewerState.interactionRevision ?? -1) > receipt.interactionRevision
      ? {}
      : {
          interactionRevision: receipt.interactionRevision,
          publishedUpvotesCount: receipt.publishedUpvotesCount,
          publishedViewerHasUpvoted: receipt.publishedViewerHasUpvoted,
        }
  return { ...viewerState, ...paired, ...receipt.viewerState, observedAt: receipt.observedAt }
}
