/** Isolate-local delivery proof. It stores bounded identities and timestamps only. */
export interface ProducerHealthReport {
  protocol_version: 1
  producer_id: string
  started_at: string
  observed_at: string
  confirmed_until: string
  state: 'healthy' | 'pending' | 'failed' | 'unverified'
  pending_count: number
  failed_count: number
  started_count: number
  acknowledged_count: number
}

export function createProducerHealth(clock: () => number = Date.now, capacity = 4096) {
  let source: { producerId: string; started: number } | undefined
  const pending = new Map<string, number>()
  const failed = new Map<string, number>()
  const acknowledged = new Set<string>()
  let startedCount = 0
  let acknowledgedCount = 0
  let unverified = false
  let blockedAt = 0
  let observed = 0

  function initialize(firstEventAt?: number) {
    if (!source) {
      const now = clock()
      // The first identity is generated synchronously by the server observation hook.
      // A bounded earlier timestamp includes that event without inventing older coverage.
      const started =
        firstEventAt !== undefined &&
        Number.isFinite(firstEventAt) &&
        firstEventAt <= now &&
        now - firstEventAt <= 1000
          ? firstEventAt
          : now
      source = { producerId: crypto.randomUUID(), started }
      observed = started
      blockedAt = started
    }
    return source
  }

  function begin(id: string, occurredAt: string) {
    const at = Date.parse(occurredAt)
    const { started } = initialize(at)
    if (pending.has(id) || failed.has(id) || acknowledged.has(id)) return
    startedCount += 1
    if (
      !Number.isFinite(at) ||
      at > clock() ||
      at < started ||
      at < observed ||
      pending.size + failed.size >= capacity
    ) {
      unverified = true
      blockedAt = Number.isFinite(at) ? Math.min(blockedAt, at) : started
      return
    }
    pending.set(id, at)
  }

  function settle(id: string, accepted: boolean) {
    initialize()
    if (acknowledged.has(id)) return
    const at = pending.get(id) ?? failed.get(id)
    if (at === undefined) {
      // An unregistered completion cannot establish a delivery frontier.
      unverified = true
      return
    }
    pending.delete(id)
    if (accepted) {
      acknowledged.add(id)
      if (acknowledged.size > capacity) {
        const oldest = acknowledged.values().next().value
        if (oldest) acknowledged.delete(oldest)
      }
      failed.delete(id)
      acknowledgedCount += 1
    } else {
      failed.set(id, at)
    }
  }

  function snapshot(): ProducerHealthReport {
    const { producerId, started } = initialize()
    const now = clock()
    if (now < observed) unverified = true
    observed = Math.max(observed, now)
    let frontier = observed
    for (const at of pending.values()) frontier = Math.min(frontier, at)
    for (const at of failed.values()) frontier = Math.min(frontier, at)
    if (unverified) frontier = Math.min(frontier, blockedAt)
    return {
      protocol_version: 1,
      producer_id: producerId,
      started_at: new Date(started).toISOString(),
      observed_at: new Date(observed).toISOString(),
      confirmed_until: new Date(frontier).toISOString(),
      state: unverified
        ? 'unverified'
        : failed.size
          ? 'failed'
          : pending.size
            ? 'pending'
            : 'healthy',
      pending_count: pending.size,
      failed_count: failed.size,
      started_count: startedCount,
      acknowledged_count: acknowledgedCount,
    }
  }
  return { begin, settle, snapshot }
}
