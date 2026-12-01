import { COMMAND_ACCOUNT_MISMATCH } from '@groupher/contracts/headers'

import type useTrans from '~/hooks/useTrans'
import { readCmdIntentErrorCode } from '~/query/mutation/cmdIntent'

/** Returns user-facing copy for a failed Dashboard save. A session change is silent. */
export function dashboardSaveError(
  error: unknown,
  t: ReturnType<typeof useTrans>['t'],
  fallback: (error: unknown) => string = String,
): string | null {
  const code = readCmdIntentErrorCode(error)
  if (code === COMMAND_ACCOUNT_MISMATCH || (error instanceof Error && error.name === 'AbortError'))
    return null
  if (code === 'account_session_not_ready') return t('dsb.save.account_not_ready')
  return fallback(error)
}
