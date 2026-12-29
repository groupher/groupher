import { describe, expect, it } from 'vitest'

import { createProducerHealth } from './producer-health.ts'

describe('producer acknowledged frontier', () => {
  it('does not jump over an earlier running tool or failed trace when later calls succeed', () => {
    let now = 1000
    const health = createProducerHealth(() => now)
    health.begin('first', new Date(now).toISOString())
    now = 2000
    health.begin('second', new Date(now).toISOString())
    now = 3000
    health.settle('second', true)
    expect(health.snapshot()).toMatchObject({
      state: 'pending',
      confirmed_until: new Date(1000).toISOString(),
    })
    health.settle('first', false)
    now = 4000
    health.begin('third', new Date(now).toISOString())
    health.settle('third', true)
    expect(health.snapshot()).toMatchObject({
      state: 'failed',
      failed_count: 1,
      confirmed_until: new Date(1000).toISOString(),
    })
    // Retrying the diagnostic delivery acknowledges the original identity, never reexecutes its tool.
    health.settle('first', true)
    expect(health.snapshot()).toMatchObject({
      state: 'healthy',
      acknowledged_count: 3,
      confirmed_until: new Date(4000).toISOString(),
    })
    health.settle('first', true)
    expect(health.snapshot().acknowledged_count).toBe(3)
  })

  it('starts lazily at the trusted first event when the real clock advances by one millisecond', () => {
    let now = 1000
    const health = createProducerHealth(() => now)
    const occurredAt = new Date(now).toISOString()
    now += 1
    health.begin('first', occurredAt)
    expect(health.snapshot()).toMatchObject({
      state: 'pending',
      started_at: occurredAt,
      confirmed_until: occurredAt,
    })
    health.settle('first', true)
    expect(health.snapshot()).toMatchObject({ state: 'healthy', acknowledged_count: 1 })
  })

  it('does not claim completeness for unregistered completions, capacity loss, or a regressed clock', () => {
    let now = 1000
    const health = createProducerHealth(() => now, 1)
    health.begin('first', new Date(now).toISOString())
    health.begin('overflow', new Date(now).toISOString())
    health.settle('first', true)
    now = 3000
    expect(health.snapshot()).toMatchObject({
      state: 'unverified',
      confirmed_until: new Date(1000).toISOString(),
    })
    const other = createProducerHealth(() => now)
    other.settle('not-started', true)
    expect(other.snapshot().state).toBe('unverified')
    const backwards = createProducerHealth(() => now)
    backwards.snapshot()
    now = 2000
    expect(backwards.snapshot().state).toBe('unverified')
  })
})
