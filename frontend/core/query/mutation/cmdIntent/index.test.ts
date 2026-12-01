import 'fake-indexeddb/auto'
import { describe, expect, it, vi } from 'vitest'

import { findDashboardIntents } from './dashboardRecovery'
import {
  CMD_INTENT_LEASE_MS,
  classifyCmdIntentError,
  createCmdIntent,
  failCmdIntent,
  isCmdIntentRetryable,
  isRecoverableCmdIntentError,
  markCmdIntentSending,
  recoverAccountIntents,
  removeCmdIntent,
  runCmdIntent,
  sendCmdIntent,
  subscribeCmdIntentChanges,
} from './index'
import { createCmdIntentRepository } from './repository'

const databaseName = (name: string): string => `cmd-intents-test-${name}-${crypto.randomUUID()}`
const T0 = Date.UTC(2026, 0, 1, 0, 0, 0)

const makeOptions = (name: string) => {
  let nowMs = Date.UTC(2026, 0, 1, 0, 0, 0)
  let n = 0
  return {
    options: {
      repository: createCmdIntentRepository({ databaseName: databaseName(name) }),
      createId: () => `attempt-${++n}`,
      now: () => nowMs,
    },
    setNow: (value: number) => {
      nowMs = value
    },
  }
}

const createInput = (overrides: Partial<Parameters<typeof createCmdIntent>[0]> = {}) => ({
  accountScope: 'user:alice',
  operation: 'comment.create',
  targetKey: 'c:POST:1',
  target: { scope: { community: 'c', thread: 'POST', articleInnerId: '1' } },
  input: 'hello world',
  commandId: '11111111-1111-4111-8111-111111111111',
  ...overrides,
})

describe('classifyCmdIntentError', () => {
  it('classifies publisher codes and GraphQL extensions.code', () => {
    expect(classifyCmdIntentError({ code: 'transport_unknown' })).toEqual({
      outcome: 'recoverable',
      reason: 'transport_unknown',
    })
    expect(classifyCmdIntentError({ code: 'command_resolution_pending' })).toEqual({
      outcome: 'recoverable',
      reason: 'command_resolution_pending',
    })
    expect(classifyCmdIntentError({ extensions: { code: '4531' } })).toEqual({
      outcome: 'recoverable',
      reason: 'command_resolution_pending',
    })
    expect(classifyCmdIntentError({ extensions: { code: 4531 } })).toEqual({
      outcome: 'recoverable',
      reason: 'command_resolution_pending',
    })
    // GraphQLRequestError shape: numeric code nested under errors[].extensions.
    expect(classifyCmdIntentError({ errors: [{ extensions: { code: 4530 } }] })).toEqual({
      outcome: 'terminal',
      reason: 'command_id_conflict',
    })
    expect(classifyCmdIntentError({ code: 'command_id_conflict' })).toEqual({
      outcome: 'terminal',
      reason: 'command_id_conflict',
    })
    expect(classifyCmdIntentError({ extensions: { code: '4538' } })).toEqual({
      outcome: 'terminal',
      reason: 'invalid_command_intent',
    })
    expect(classifyCmdIntentError(null).outcome).toBe('recoverable')
    expect(isRecoverableCmdIntentError({ code: 'command_id_conflict' })).toBe(false)
  })
})

describe('createCmdIntent', () => {
  it('creates a pending intent and reuses the same commandId without clobbering status', async () => {
    const { options } = makeOptions('create')
    const first = await createCmdIntent(createInput(), options)
    expect(first?.status).toBe('pending')

    await options.repository.patch(first!.commandId, {
      status: 'unknown',
      reason: 'transport_unknown',
    })
    const again = await createCmdIntent(createInput(), options)
    expect(again?.status).toBe('unknown')
    expect(again?.commandId).toBe(first?.commandId)
  })
})

describe('markCmdIntentSending', () => {
  it('opens a sending lease and parks unknown once the retry window closes', async () => {
    const { options, setNow } = makeOptions('window')
    const intent = await createCmdIntent(createInput(), options)
    const sending = await markCmdIntentSending(intent!.commandId, 'user:alice', options)
    expect(sending?.status).toBe('sending')
    expect(sending?.firstAttemptAt).toBe(intent?.createdAt)

    // Advance past the 24h retry window; the next lease must be refused and the
    // intent parked as `unknown` (待核对) with an expiry marker, not `rejected`.
    setNow(Date.UTC(2026, 0, 2, 0, 0, 0))
    const refused = await markCmdIntentSending(intent!.commandId, 'user:alice', options)
    expect(refused).toBeNull()
    const after = await options.repository.get(intent!.commandId)
    expect(after?.status).toBe('unknown')
    expect(after?.reason).toBe('command_result_expired')
    expect(after?.expiredAt).toBe(Date.UTC(2026, 0, 2, 0, 0, 0))
  })
})

describe('failCmdIntent', () => {
  it('parks recoverable and reconcile failures as unknown, entry rejections as rejected', async () => {
    const { options: opt } = makeOptions('fail')

    const a = await createCmdIntent(createInput(), opt)
    const aSending = await markCmdIntentSending(a!.commandId, 'user:alice', opt)
    const classification = await failCmdIntent(
      a!.commandId,
      'user:alice',
      aSending!.attemptId,
      { code: 'command_resolution_pending' },
      opt,
    )
    expect(classification?.outcome).toBe('recoverable')
    expect((await opt.repository.get(a!.commandId))?.status).toBe('unknown')

    // reconcile terminal (conflict) keeps `unknown` (待核对)
    const b = await createCmdIntent(
      createInput({ commandId: '22222222-2222-4222-8222-222222222222' }),
      opt,
    )
    const bSending = await markCmdIntentSending(b!.commandId, 'user:alice', opt)
    await failCmdIntent(
      b!.commandId,
      'user:alice',
      bSending!.attemptId,
      { code: 'command_id_conflict' },
      opt,
    )
    expect((await opt.repository.get(b!.commandId))?.status).toBe('unknown')

    // entry rejection (invalid intent) on first attempt → rejected
    const c = await createCmdIntent(
      createInput({ commandId: '33333333-3333-4333-8333-333333333333' }),
      opt,
    )
    const cSending = await markCmdIntentSending(c!.commandId, 'user:alice', opt)
    await failCmdIntent(
      c!.commandId,
      'user:alice',
      cSending!.attemptId,
      { code: 'invalid_command_intent' },
      opt,
    )
    expect((await opt.repository.get(c!.commandId))?.status).toBe('rejected')
  })

  it('keeps an entry rejection as unknown when a prior attempt was left unknown', async () => {
    const { options: opt } = makeOptions('fail-prior-unknown')
    const intent = await createCmdIntent(createInput(), opt)
    const first = await markCmdIntentSending(intent!.commandId, 'user:alice', opt)
    await failCmdIntent(
      intent!.commandId,
      'user:alice',
      first!.attemptId,
      { code: 'transport_unknown' },
      opt,
    )
    expect((await opt.repository.get(intent!.commandId))?.status).toBe('unknown')

    // A later entry rejection cannot rule out the earlier unknown attempt.
    const second = await markCmdIntentSending(intent!.commandId, 'user:alice', opt)
    await failCmdIntent(
      intent!.commandId,
      'user:alice',
      second!.attemptId,
      { code: 'command_id_required' },
      opt,
    )
    expect((await opt.repository.get(intent!.commandId))?.status).toBe('unknown')
    expect((await opt.repository.get(intent!.commandId))?.reason).toBe('command_id_required')
  })
})

describe('recoverAccountIntents', () => {
  it('flips an expired in-flight sending to unknown and returns only unknown intents', async () => {
    const { options: opt, setNow } = makeOptions('recover')
    const a = await createCmdIntent(createInput(), opt)
    await markCmdIntentSending(a!.commandId, 'user:alice', opt)

    // Advance past the lease so a's in-flight attempt may be reclaimed, while a
    // sibling tab's fresh lease would be preserved (P1-3).
    setNow(T0 + CMD_INTENT_LEASE_MS + 1000)

    const b = await createCmdIntent(
      createInput({ commandId: '33333333-3333-4333-8333-333333333333' }),
      opt,
    )
    const bSending = await markCmdIntentSending(b!.commandId, 'user:alice', opt)
    await failCmdIntent(
      b!.commandId,
      'user:alice',
      bSending!.attemptId,
      { code: 'command_id_conflict' },
      opt,
    )

    const unknown = await recoverAccountIntents('user:alice', opt)
    expect(unknown.map(({ commandId }) => commandId).sort()).toEqual(
      [a!.commandId, b!.commandId].sort(),
    )
    expect((await opt.repository.get(a!.commandId))?.status).toBe('unknown')
    expect((await opt.repository.get(b!.commandId))?.status).toBe('unknown')
  })
})

describe('sendCmdIntent', () => {
  it('removes the intent on success and rethrows a classified failure', async () => {
    const { options: opt } = makeOptions('send')
    const intent = await createCmdIntent(createInput(), opt)

    const sent = await sendCmdIntent(intent!.commandId, 'user:alice', async () => 'ok', opt)
    expect(sent.result).toBe('ok')
    expect(await opt.repository.get(intent!.commandId)).toBeNull()

    const failing = await createCmdIntent(
      createInput({ commandId: '44444444-4444-4444-8444-444444444444' }),
      opt,
    )
    await expect(
      sendCmdIntent(
        failing!.commandId,
        'user:alice',
        async () => {
          throw { code: 'command_result_unavailable' }
        },
        opt,
      ),
    ).rejects.toEqual({ code: 'command_result_unavailable' })
    // reconcile terminal stays `unknown` (待核对)
    expect((await opt.repository.get(failing!.commandId))?.status).toBe('unknown')
    expect((await opt.repository.get(failing!.commandId))?.reason).toBe(
      'command_result_unavailable',
    )
  })

  it('releases a claim without sending when the account changes during the IndexedDB claim', async () => {
    const { options } = makeOptions('cancel-claim')
    const controller = new AbortController()
    const intent = await createCmdIntent(createInput(), options)
    const claim = options.repository.claimSending
    vi.spyOn(options.repository, 'claimSending').mockImplementationOnce(async (...args) => {
      const result = await claim(...args)
      controller.abort()
      return result
    })
    const executor = vi.fn(async () => 'ok')

    await expect(
      sendCmdIntent(intent!.commandId, 'user:alice', executor, {
        ...options,
        signal: controller.signal,
      }),
    ).rejects.toMatchObject({ name: 'AbortError' })

    expect(executor).not.toHaveBeenCalled()
    expect(await options.repository.get(intent!.commandId)).toMatchObject({
      status: 'pending',
      firstAttemptAt: null,
      attemptId: null,
    })
    await expect(
      sendCmdIntent(intent!.commandId, 'user:alice', executor, options),
    ).resolves.toMatchObject({ result: 'ok' })
  })

  it('keeps a server-rejected account mismatch recoverable for the original account', async () => {
    const { options } = makeOptions('account-mismatch')
    const input = createInput()
    await createCmdIntent(input, options)
    const mismatch = { errors: [{ extensions: { code: 'command_account_mismatch' } }] }
    await expect(
      sendCmdIntent(
        input.commandId,
        input.accountScope,
        async () => {
          throw mismatch
        },
        options,
      ),
    ).rejects.toBe(mismatch)
    expect(await options.repository.get(input.commandId)).toMatchObject({
      accountScope: input.accountScope,
      status: 'pending',
      firstAttemptAt: null,
      attemptId: null,
    })
    await expect(
      sendCmdIntent(input.commandId, input.accountScope, async () => 'confirmed', options),
    ).resolves.toMatchObject({ result: 'confirmed' })
  })

  it('returns an already confirmed result when the account changes after dispatch', async () => {
    const controller = new AbortController()
    await expect(
      runCmdIntent({
        ...createInput({ commandId: '77777777-7777-4777-8777-777777777777' }),
        signal: controller.signal,
        executor: async () => {
          controller.abort()
          return 'confirmed'
        },
      }),
    ).resolves.toBe('confirmed')
  })

  it('guards against retrying another account and unknown commands', async () => {
    const { options: opt } = makeOptions('guard')
    const intent = await createCmdIntent(createInput(), opt)
    await expect(
      sendCmdIntent(intent!.commandId, 'user:bob', async () => 'ok', opt),
    ).rejects.toThrow(/unknown command/)
  })

  it('keeps a permission denial as unknown when a prior attempt was left unknown (P1-4)', async () => {
    const { options: opt } = makeOptions('send-permission')
    const intent = await createCmdIntent(createInput(), opt)

    // First attempt: transport loss leaves the outcome unknown (待核对).
    await expect(
      sendCmdIntent(
        intent!.commandId,
        'user:alice',
        async () => {
          throw { code: 'transport_unknown' }
        },
        opt,
      ),
    ).rejects.toEqual({ code: 'transport_unknown' })
    expect((await opt.repository.get(intent!.commandId))?.status).toBe('unknown')

    // Retry walks unknown → sending → 4616. The permission denial on the second
    // attempt cannot prove the first attempt never committed, so the intent must
    // stay `unknown` (待核对), never `rejected`.
    await expect(
      sendCmdIntent(
        intent!.commandId,
        'user:alice',
        async () => {
          throw { extensions: { code: 4616 } }
        },
        opt,
      ),
    ).rejects.toEqual({ extensions: { code: 4616 } })
    const after = await opt.repository.get(intent!.commandId)
    expect(after?.status).toBe('unknown')
    expect(after?.reason).toBe('permission_denied')
  })
})

describe('isCmdIntentRetryable', () => {
  it('allows pending and recoverable-unknown, refuses rejected, expired and reconcile-terminal', async () => {
    const { options: opt, setNow } = makeOptions('retryable')
    const pending = await createCmdIntent(createInput(), opt)
    expect(isCmdIntentRetryable(pending!, T0)).toBe(true)

    const pSending = await markCmdIntentSending(pending!.commandId, 'user:alice', opt)
    await failCmdIntent(
      pending!.commandId,
      'user:alice',
      pSending!.attemptId,
      { code: 'transport_unknown' },
      opt,
    )
    expect(isCmdIntentRetryable((await opt.repository.get(pending!.commandId))!, T0 + 1000)).toBe(
      true,
    )

    const conflict = await createCmdIntent(
      createInput({ commandId: '55555555-5555-4555-8555-555555555555' }),
      opt,
    )
    const cSending = await markCmdIntentSending(conflict!.commandId, 'user:alice', opt)
    await failCmdIntent(
      conflict!.commandId,
      'user:alice',
      cSending!.attemptId,
      { code: 'command_id_conflict' },
      opt,
    )
    expect(isCmdIntentRetryable((await opt.repository.get(conflict!.commandId))!, T0 + 1000)).toBe(
      false,
    )

    const rejected = await createCmdIntent(
      createInput({ commandId: '66666666-6666-4666-8666-666666666666' }),
      opt,
    )
    const rSending = await markCmdIntentSending(rejected!.commandId, 'user:alice', opt)
    await failCmdIntent(
      rejected!.commandId,
      'user:alice',
      rSending!.attemptId,
      { code: 'invalid_command_intent' },
      opt,
    )
    expect(isCmdIntentRetryable((await opt.repository.get(rejected!.commandId))!, T0 + 1000)).toBe(
      false,
    )

    const expired = await createCmdIntent(
      createInput({ commandId: '77777777-7777-4777-8777-777777777777' }),
      opt,
    )
    await markCmdIntentSending(expired!.commandId, 'user:alice', opt)
    setNow(T0 + 24 * 60 * 60 * 1000)
    await markCmdIntentSending(expired!.commandId, 'user:alice', opt)
    expect(
      isCmdIntentRetryable(
        (await opt.repository.get(expired!.commandId))!,
        T0 + 24 * 60 * 60 * 1000,
      ),
    ).toBe(false)
  })
})

describe('removeCmdIntent', () => {
  it('deletes a confirmed intent', async () => {
    const { options: opt } = makeOptions('remove')
    const intent = await createCmdIntent(createInput(), opt)
    await removeCmdIntent(intent!.commandId, opt)
    expect(await opt.repository.get(intent!.commandId)).toBeNull()
  })
})

describe('superseding and retry windows (#1, #6)', () => {
  it('supersedes an older pending intent for the same dashboard target', async () => {
    const { options } = makeOptions('supersede')

    const older = await createCmdIntent(
      createInput({
        commandId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        operation: 'dashboard.update_section',
        targetKey: 'community:acme',
        target: { community: 'acme' },
        input: { field: 'pagi_mode', params: { expectedRevision: 1 } },
      }),
      options,
    )

    const newer = await createCmdIntent(
      createInput({
        commandId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
        operation: 'dashboard.update_section',
        targetKey: 'community:acme',
        target: { community: 'acme' },
        input: { field: 'pagi_mode', params: { expectedRevision: 2 } },
      }),
      options,
    )

    const parked = await options.repository.get(older!.commandId)
    expect(parked?.status).toBe('superseded')
    expect(isCmdIntentRetryable(parked!)).toBe(false)
    expect((await options.repository.get(newer!.commandId))?.status).toBe('pending')

    // A different field on the same community is a separate intent.
    const layout = await createCmdIntent(
      createInput({
        commandId: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
        operation: 'dashboard.update_section',
        targetKey: 'community:acme',
        target: { community: 'acme' },
        input: { field: 'layout', params: { expectedRevision: 2 } },
      }),
      options,
    )
    expect((await options.repository.get(layout!.commandId))?.status).toBe('pending')
  })

  it('keeps a never-sent pending intent retryable past 24h, but expires a sent one', async () => {
    const { options, setNow } = makeOptions('window')
    const T0 = Date.UTC(2026, 0, 1, 0, 0, 0)
    setNow(T0)

    const pending = await createCmdIntent(
      createInput({ commandId: 'dddddddd-dddd-4ddd-8ddd-dddddddddddd' }),
      options,
    )
    setNow(T0 + 48 * 60 * 60 * 1000)
    const reloaded = await options.repository.get(pending!.commandId)
    expect(reloaded!.firstAttemptAt).toBeNull()
    expect(isCmdIntentRetryable(reloaded!, Date.now())).toBe(true)

    const sent = await createCmdIntent(
      createInput({ commandId: 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee' }),
      options,
    )
    const leased = await markCmdIntentSending(sent!.commandId, 'user:alice', options)
    expect(leased?.firstAttemptAt).toBe(T0 + 48 * 60 * 60 * 1000)
    setNow(T0 + 48 * 60 * 60 * 1000 + 24 * 60 * 60 * 1000 + 1)
    const expired = await options.repository.get(sent!.commandId)
    expect(isCmdIntentRetryable(expired!)).toBe(false)
  })

  it('keeps a takeover reason so a later permission denial stays parked', async () => {
    const { options, setNow } = makeOptions('takeover')
    const T0 = Date.UTC(2026, 0, 1, 0, 0, 0)
    setNow(T0)

    const intent = await createCmdIntent(createInput(), options)
    const leased = await markCmdIntentSending(intent!.commandId, 'user:alice', options)
    expect(leased).not.toBeNull()

    // Another tab crashes mid-flight; after the lease expires the command is
    // recovered as unknown and must keep a reason so a 4616 later stays parked.
    setNow(T0 + CMD_INTENT_LEASE_MS + 1000)
    const recovered = await recoverAccountIntents('user:alice', options)
    const recoveredIntent = recovered.find((item) => item.commandId === intent!.commandId)!
    expect(recoveredIntent.status).toBe('unknown')
    expect(recoveredIntent.reason).toBe('transport_unknown')

    // A retry then hits a permission denial; the earlier unknown attempt
    // forbids turning this into `rejected`, so it stays parked for review.
    await expect(
      sendCmdIntent(
        intent!.commandId,
        'user:alice',
        async () => {
          throw { extensions: { code: 4616 } }
        },
        options,
      ),
    ).rejects.toBeTruthy()
    const after = await options.repository.get(intent!.commandId)
    expect(after?.status).toBe('unknown')
    expect(after?.reason).toBe('permission_denied')
    expect(isCmdIntentRetryable(after!)).toBe(false)
  })
})

const dashboardInput = (field: string, params: Record<string, unknown>) => ({
  field,
  params: { community: 'acme', ...params },
})

const dashboardCreate = (overrides: Partial<Parameters<typeof createCmdIntent>[0]> = {}) => ({
  accountScope: 'user:alice',
  operation: 'dashboard.update_section',
  targetKey: 'community:acme',
  target: { community: 'acme' },
  input: dashboardInput('content_shadow', { enabled: true }),
  commandId: 'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  ...overrides,
})

describe('supersede coverage and in-flight guards (#1, #2, #3)', () => {
  it('leaves exactly one sendable intent when two saves of one field interleave', async () => {
    const { options } = makeOptions('concurrent')

    // Both creates run their read/write phases interleaved: the supersede must
    // happen inside the same transaction as the put, or each would supersede
    // the other and neither could be sent.
    const [first, second] = await Promise.all([
      createCmdIntent(
        dashboardCreate({ commandId: 'aaaaaaaa-1111-4111-8111-111111111111' }),
        options,
      ),
      createCmdIntent(
        dashboardCreate({
          commandId: 'bbbbbbbb-2222-4222-8222-222222222222',
          input: dashboardInput('content_shadow', { enabled: false }),
        }),
        options,
      ),
    ])

    const records = await Promise.all(
      [first!.commandId, second!.commandId].map((id) => options.repository.get(id)),
    )
    const sendable = records.filter((record) => record && isCmdIntentRetryable(record))
    expect(sendable).toHaveLength(1)
    expect(sendable[0]!.status).toBe('pending')
  })

  it('keeps disjoint write scopes of the same field sendable (base-info sub-tabs)', async () => {
    const { options } = makeOptions('coverage')

    const basic = await createCmdIntent(
      dashboardCreate({
        commandId: 'aaaaaaaa-3333-4333-8333-333333333333',
        input: dashboardInput('base_info', { title: 'New title', desc: 'New desc' }),
      }),
      options,
    )
    const logos = await createCmdIntent(
      dashboardCreate({
        commandId: 'bbbbbbbb-4444-4444-8444-444444444444',
        input: dashboardInput('base_info', { logo: 'logo.png', favicon: 'favicon.ico' }),
      }),
      options,
    )

    expect((await options.repository.get(basic!.commandId))?.status).toBe('pending')
    expect((await options.repository.get(logos!.commandId))?.status).toBe('pending')

    // A later save that covers the BASIC keys does supersede the older edit.
    await createCmdIntent(
      dashboardCreate({
        commandId: 'cccccccc-5555-4555-8555-555555555555',
        input: dashboardInput('base_info', { title: 'Final', desc: 'Final', logo: 'logo.png' }),
      }),
      options,
    )
    expect((await options.repository.get(basic!.commandId))?.status).toBe('superseded')
  })

  it('supersedes an in-flight attempt on confirmed success and refuses its late failure', async () => {
    const { options } = makeOptions('inflight')

    const older = await createCmdIntent(
      dashboardCreate({ commandId: 'aaaaaaaa-6666-4666-8666-666666666666' }),
      options,
    )
    const olderAttempt = await markCmdIntentSending(older!.commandId, 'user:alice', options)
    expect(olderAttempt?.status).toBe('sending')

    const newer = await createCmdIntent(
      dashboardCreate({
        commandId: 'bbbbbbbb-7777-4777-8777-777777777777',
        input: dashboardInput('content_shadow', { enabled: false }),
      }),
      options,
    )

    await sendCmdIntent(newer!.commandId, 'user:alice', async () => 'ok', options)

    // The older attempt times out after the newer save was confirmed.
    const lateFailure = await failCmdIntent(
      older!.commandId,
      'user:alice',
      olderAttempt!.attemptId,
      { code: 'transport_unknown' },
      options,
    )
    expect(lateFailure).toBeNull()
    const record = await options.repository.get(older!.commandId)
    expect(record?.status).toBe('superseded')
    expect(isCmdIntentRetryable(record!)).toBe(false)
  })

  it('refuses to hand a superseded intent to the executor (check-then-claim race)', async () => {
    const { options } = makeOptions('race')

    const older = await createCmdIntent(
      dashboardCreate({ commandId: 'aaaaaaaa-8888-4888-8888-888888888888' }),
      options,
    )
    // Simulate the newer save landing between the retryable check and the claim.
    await createCmdIntent(
      dashboardCreate({
        commandId: 'bbbbbbbb-9999-4999-8999-999999999999',
        input: dashboardInput('content_shadow', { enabled: false }),
      }),
      options,
    )

    let called = false
    await expect(
      sendCmdIntent(
        older!.commandId,
        'user:alice',
        async () => {
          called = true
        },
        options,
      ),
    ).rejects.toBeTruthy()
    expect(called).toBe(false)
  })
})

describe('parking and notification (#4, #5)', () => {
  it('parks a first-attempt permission denial as unknown, never rejected', async () => {
    const { options } = makeOptions('first-4616')
    const intent = await createCmdIntent(dashboardCreate(), options)
    const sending = await markCmdIntentSending(intent!.commandId, 'user:alice', options)

    await failCmdIntent(
      intent!.commandId,
      'user:alice',
      sending!.attemptId,
      { extensions: { code: 4616 } },
      options,
    )

    const record = await options.repository.get(intent!.commandId)
    expect(record?.status).toBe('unknown')
    expect(record?.reason).toBe('permission_denied')
    // Parked-only: listed for review, not offered as a retry.
    const listed = await findDashboardIntents('user:alice', 'acme', options)
    expect(listed.map((item) => item.commandId)).toContain(intent!.commandId)
    expect(isCmdIntentRetryable(record!)).toBe(false)
  })

  it('notifies subscribers after a failed attempt so the notice refreshes', async () => {
    const { options } = makeOptions('notify-failure')
    const intent = await createCmdIntent(dashboardCreate(), options)

    let notifications = 0
    const unsubscribe = subscribeCmdIntentChanges(() => {
      notifications += 1
    })
    try {
      await expect(
        sendCmdIntent(
          intent!.commandId,
          'user:alice',
          async () => {
            throw { code: 'transport_unknown' }
          },
          options,
        ),
      ).rejects.toBeTruthy()
      expect(notifications).toBeGreaterThan(0)
    } finally {
      unsubscribe()
    }
  })

  it("surfaces a sibling tab's expired lease for retry", async () => {
    const { options, setNow } = makeOptions('lease-scan')
    const intent = await createCmdIntent(dashboardCreate(), options)
    await markCmdIntentSending(intent!.commandId, 'user:alice', options)

    // A crashed sibling tab leaves `sending` behind; the retry entry scans only
    // after the lease expires, so the scan itself must reclaim it.
    setNow(T0 + CMD_INTENT_LEASE_MS + 1000)
    const listed = await findDashboardIntents('user:alice', 'acme', options)
    expect(listed.map((item) => item.commandId)).toContain(intent!.commandId)
    expect(listed.find((item) => item.commandId === intent!.commandId)?.status).toBe('unknown')
  })
})

describe('late success and theme dependency (#1 new, #2 new)', () => {
  it('keeps a newer pending save sendable when an older in-flight attempt succeeds late', async () => {
    const { options } = makeOptions('late-success')

    const older = await createCmdIntent(
      dashboardCreate({ commandId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa' }),
      options,
    )

    // B is persisted while A is still in flight; then A resolves successfully.
    const newer = await sendCmdIntent(
      older!.commandId,
      'user:alice',
      async () => {
        const created = await createCmdIntent(
          dashboardCreate({
            commandId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
            input: dashboardInput('content_shadow', { enabled: false }),
          }),
          options,
        )
        expect(created?.commandId).toBe('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb')
        return 'late-ok'
      },
      options,
    )

    expect(newer).toBeDefined()
    const newerRecord = await options.repository.get('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb')
    expect(newerRecord?.status).toBe('pending')
    expect(isCmdIntentRetryable(newerRecord!)).toBe(true)
  })

  it('never supersedes a saved custom palette when a built-in theme is selected', async () => {
    const { options } = makeOptions('theme-pair')

    const save = await createCmdIntent(
      createInput({
        commandId: 'aaaaaaaa-cccc-4ccc-8ccc-cccccccccccc',
        operation: 'dashboard.save_custom_theme_preset',
        targetKey: 'community:acme',
        target: { community: 'acme' },
        input: { themePreset: 'custom', themePresetBase: 'claude', themeOverwrite: '{}' },
      }),
      options,
    )
    const select = await createCmdIntent(
      createInput({
        commandId: 'bbbbbbbb-dddd-4ddd-8ddd-dddddddddddd',
        operation: 'dashboard.select_theme_preset',
        targetKey: 'community:acme',
        target: { community: 'acme' },
        input: { themePreset: 'claude' },
      }),
      options,
    )

    // Saving colors and choosing a preset write different fields: both must
    // stay recoverable and replay in the original order (save, then select).
    expect((await options.repository.get(save!.commandId))?.status).toBe('pending')
    expect((await options.repository.get(select!.commandId))?.status).toBe('pending')

    // A second selection only supersedes the earlier selection.
    await createCmdIntent(
      createInput({
        commandId: 'cccccccc-eeee-4eee-8eee-eeeeeeeeeeee',
        operation: 'dashboard.select_theme_preset',
        targetKey: 'community:acme',
        target: { community: 'acme' },
        input: { themePreset: 'slate' },
      }),
      options,
    )
    expect((await options.repository.get(select!.commandId))?.status).toBe('superseded')
    expect((await options.repository.get(save!.commandId))?.status).toBe('pending')
  })

  it('holds a theme selection until the earlier custom-palette save is confirmed', async () => {
    const { options: opt, setNow } = makeOptions('theme-predecessor')
    setNow(T0)
    const save = await createCmdIntent(
      createInput({
        operation: 'dashboard.save_custom_theme_preset',
        targetKey: 'community:c',
        target: { community: 'c' },
        input: { themePreset: 'custom', themePresetBase: 'claude', themeOverwrite: '{}' },
        commandId: '22222222-2222-4222-8222-222222222221',
      }),
      opt,
    )
    setNow(T0 + 1000)
    const select = await createCmdIntent(
      createInput({
        operation: 'dashboard.select_theme_preset',
        targetKey: 'community:c',
        target: { community: 'c' },
        input: { themePreset: 'claude' },
        commandId: '22222222-2222-4222-8222-222222222222',
      }),
      opt,
    )

    const executor = vi.fn(async () => 'ok')
    await expect(
      sendCmdIntent(select!.commandId, 'user:alice', executor, opt),
    ).rejects.toMatchObject({
      code: 'command_resolution_pending',
      details: { blockedBy: save!.commandId },
    })
    expect(executor).not.toHaveBeenCalled()
    // The selection stays persisted and unsent, not rejected.
    expect((await opt.repository.get(select!.commandId))?.status).toBe('pending')

    // Once the palette save is confirmed and removed, the selection is sendable.
    await removeCmdIntent(save!.commandId, opt)
    await expect(
      sendCmdIntent(select!.commandId, 'user:alice', executor, opt),
    ).resolves.toMatchObject({ result: 'ok' })
    expect(executor).toHaveBeenCalledTimes(1)
  })

  it('does not wedge a theme selection behind a palette save that can never run again', async () => {
    const { options: opt, setNow } = makeOptions('theme-predecessor-parked')
    setNow(T0)
    const save = await createCmdIntent(
      createInput({
        operation: 'dashboard.save_custom_theme_preset',
        targetKey: 'community:c',
        target: { community: 'c' },
        input: { themePreset: 'custom', themePresetBase: 'claude', themeOverwrite: '{}' },
        commandId: '33333333-3333-4333-8333-333333333331',
      }),
      opt,
    )
    const attempt = await markCmdIntentSending(save!.commandId, 'user:alice', opt)
    await failCmdIntent(
      save!.commandId,
      'user:alice',
      attempt!.attemptId,
      { code: 'command_id_conflict' },
      opt,
    )

    setNow(T0 + 1000)
    const select = await createCmdIntent(
      createInput({
        operation: 'dashboard.select_theme_preset',
        targetKey: 'community:c',
        target: { community: 'c' },
        input: { themePreset: 'claude' },
        commandId: '33333333-3333-4333-8333-333333333332',
      }),
      opt,
    )

    // The conflicting save is parked as reconcile-only: it will never resend,
    // so it must not block the selection forever.
    await expect(
      sendCmdIntent(select!.commandId, 'user:alice', async () => 'ok', opt),
    ).resolves.toMatchObject({ result: 'ok' })
  })
})
