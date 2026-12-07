import {
  readSessionReceipt,
  removeSessionReceipt,
  writeSessionReceipt,
} from '../../sessionReceiptStorage'
import { CMD_INTENT_RETRY_WINDOW_MS } from '../cmdIntent/types'

type TPendingReaction = {
  schemaVersion: number
  expiresAt: number
  commandId: string
  next: boolean
}

/** Retains a set-state identity across an uncertain response or a page reload in the same tab. */
export function pendingReaction(
  account: string,
  queue: string,
  operation: string,
  entity: string,
  next: boolean,
  requestedId?: string,
) {
  const key = `groupher:pending-reaction:${JSON.stringify([account, queue, operation, entity])}`
  const previous = readSessionReceipt<TPendingReaction>(
    key,
    1,
    (value) => typeof value.commandId === 'string' && value.next === next,
  )
  const commandId = requestedId || previous?.commandId
  const expiresAt =
    previous && previous.commandId === commandId
      ? previous.expiresAt
      : Date.now() + CMD_INTENT_RETRY_WINDOW_MS
  return { key, next, commandId, expiresAt }
}

function uncertain(error: unknown): boolean {
  if (error instanceof TypeError) return true
  if (!error || typeof error !== 'object') return false
  const failure = error as {
    name?: string
    response?: { status: number }
    errors?: { extensions?: { code?: string | number } }[]
  }
  const code = failure.errors?.[0]?.extensions?.code
  if (code != null) return String(code) === '4531' || code === 'command_resolution_pending'
  return failure.name === 'GraphQLResponseError' || (failure.response?.status ?? 0) >= 500
}

/** Replays an uncertain transport once with identical input, keeping the ID for a later explicit retry. */
export async function sendReaction<T>(
  reaction: ReturnType<typeof pendingReaction>,
  commandId: string,
  send: () => Promise<T>,
): Promise<T> {
  const { key, next, expiresAt } = reaction
  writeSessionReceipt<TPendingReaction>(key, {
    schemaVersion: 1,
    expiresAt,
    next,
    commandId,
  })
  try {
    let result: T
    try {
      result = await send()
    } catch (error) {
      if (!uncertain(error)) throw error
      await new Promise((resolve) => setTimeout(resolve, 250))
      result = await send()
    }
    removeSessionReceipt(key)
    return result
  } catch (error) {
    if (!uncertain(error)) removeSessionReceipt(key)
    throw error
  }
}
