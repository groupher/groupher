export const CMD_INTENT_SCHEMA_VERSION = 1

/** Hours a client keeps retrying one command before the server's 24h result window closes. */
export const CMD_INTENT_RETRY_WINDOW_MS = 24 * 60 * 60 * 1000

export type TCmdIntentStatus = 'pending' | 'sending' | 'unknown' | 'rejected' | 'superseded'

/**
 * Recoverable outcomes keep the intent (and any optimistic row) so the same
 * commandId can be retried later. Terminal outcomes stop resending; the client
 * must reconcile against the current authority state instead.
 */
export type TCmdIntentRecoverableReason = 'transport_unknown' | 'command_resolution_pending'

export type TCmdIntentTerminalReason =
  | 'command_id_conflict'
  | 'command_result_unavailable'
  | 'command_result_expired'
  | 'command_id_required'
  | 'command_id_invalid'
  | 'unsupported_command_resource'
  | 'command_invalid_result'
  | 'invalid_command_intent'
  | 'permission_denied'
  | 'superseded'

export type TCmdIntentReason = TCmdIntentRecoverableReason | TCmdIntentTerminalReason

export type TCmdIntent = {
  commandId: string
  accountScope: string
  /** Stable operation identity, e.g. `comment.create` or `dashboard.update_section`. */
  operation: string
  /** Index key used to locate intents for one entity without a full scan. */
  targetKey: string
  /** Serializable target identity used to rebuild optimistic rows during recovery. */
  target: unknown
  /** Serializable mutation input, replayed verbatim on retry. */
  input: unknown
  schemaVersion: number
  status: TCmdIntentStatus
  createdAt: number
  firstAttemptAt: number | null
  attemptId: string | null
  attemptedAt: number | null
  expiredAt: number | null
  reason: TCmdIntentReason | null
}

export type TCmdIntentCreateInput = {
  accountScope: string
  operation: string
  targetKey: string
  target: unknown
  input: unknown
  commandId?: string
}
