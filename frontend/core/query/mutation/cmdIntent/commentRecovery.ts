import { COMMAND_ACCOUNT_MISMATCH } from '@groupher/contracts/headers'
import type { QueryClient } from '@tanstack/react-query'

import type { TComment } from '~/spec'

import {
  commentQueryTargets,
  insertPendingComment,
  insertPendingReply,
  makePendingComment,
  patchCommentEverywhere,
  type TCommentLifecycleTarget,
} from '../comment/cache'
import { createCommentOperation, replyCommentOperation } from '../comment/lifecycle'
import { commentCacheEntries } from '../comment/pages'
import type { TOperationContext } from '../optimistic/types'
import { isCmdIntentRetryable, readCmdIntentErrorCode, removeCmdIntent } from './index'
import { cmdIntentRepository } from './repository'
import type { TCmdIntent } from './types'

/** Comment operations that persist an intent and support cross-refresh recovery. */
export const COMMENT_INTENT_OPERATIONS: ReadonlySet<string> = new Set([
  'comment.create',
  'comment.reply',
])

const isCommentIntent = (intent: TCmdIntent): boolean =>
  COMMENT_INTENT_OPERATIONS.has(intent.operation)

const findInnerId = (entries: TComment[], innerId: string): TComment | null => {
  for (const entry of entries) {
    if (String(entry.innerId) === innerId) return entry
    const nested = findInnerId(entry.replies || [], innerId)
    if (nested) return nested
  }
  return null
}

/** Whether a pending entity for one command is already present in any loaded comment query. */
export const hasPendingComment = (
  queryClient: QueryClient,
  scope: TCommentLifecycleTarget['scope'],
  commandId: string,
): boolean => {
  const innerId = `pending:${commandId}`
  for (const { queryKey } of commentQueryTargets(queryClient, scope)) {
    const entries = commentCacheEntries(queryClient.getQueryData(queryKey))
    if (findInnerId(entries, innerId)) return true
  }
  return false
}

/**
 * Re-inserts an `unknown` comment intent's optimistic row into loaded comment
 * queries. Idempotent: a command that already shows its pending entity is left
 * untouched, so repeated runs on query-cache churn never duplicate the row. It
 * also re-checks IndexedDB so an intent reconciled (and removed) in the
 * meantime is never re-inserted (P1-5).
 */
export const reinsertPendingComment = async (
  queryClient: QueryClient,
  intent: TCmdIntent,
  isActive: () => boolean,
): Promise<void> => {
  if (!isCommentIntent(intent)) return
  const current = await cmdIntentRepository.get(intent.commandId)
  if (!isActive() || !current || current.accountScope !== intent.accountScope) return
  if (!isCmdIntentRetryable(current)) return
  const target = intent.target as TCommentLifecycleTarget
  if (hasPendingComment(queryClient, target.scope, intent.commandId)) return
  const context: TOperationContext = {
    queryClient,
    accountScope: intent.accountScope,
    commandId: intent.commandId,
  }
  const pending = makePendingComment(context, target, intent.input as string)
  if (intent.operation === 'comment.reply' && target.parentId != null) {
    insertPendingReply(queryClient, target.scope, String(target.parentId), pending)
  } else {
    insertPendingComment(queryClient, target.scope, pending)
  }
}

/**
 * Re-runs one `unknown` comment intent's transport and reconcile with its
 * original commandId, so the server deduplicates instead of creating a second
 * comment. Returns the created/confirmed comment result, or null when the
 * intent is missing, belongs to another account, or is not a comment intent.
 */
export const retryCommentIntent = async (
  queryClient: QueryClient,
  accountScope: string,
  commandId: string,
  signal: AbortSignal,
): Promise<unknown> => {
  const intent = await cmdIntentRepository.get(commandId)
  if (
    signal.aborted ||
    !intent ||
    intent.accountScope !== accountScope ||
    !isCommentIntent(intent) ||
    !isCmdIntentRetryable(intent)
  )
    return null
  const operation =
    intent.operation === 'comment.reply' ? replyCommentOperation : createCommentOperation
  const target = intent.target as TCommentLifecycleTarget
  const input = intent.input as string
  const context: TOperationContext = { queryClient, accountScope, commandId, signal }
  try {
    const result = await operation.execute(context, target, input)
    if (signal.aborted) return null
    operation.reconcile(context, target, input, result)
    return result
  } catch (error) {
    if (readCmdIntentErrorCode(error) === COMMAND_ACCOUNT_MISMATCH) return null
    throw error
  }
}

/**
 * Abandons a comment intent: drops its optimistic row and removes the local
 * record. Used by "discard" on a never-sent (`pending`) or unconfirmed
 * (`unknown`) command.
 */
export const discardCommentIntent = async (
  queryClient: QueryClient,
  accountScope: string,
  commandId: string,
): Promise<boolean> => {
  const intent = await cmdIntentRepository.get(commandId)
  if (!intent || intent.accountScope !== accountScope || !isCommentIntent(intent)) return false

  const target = intent.target as TCommentLifecycleTarget
  patchCommentEverywhere(queryClient, target.scope, `pending:${commandId}`, () => null)
  await removeCmdIntent(commandId)

  return true
}
