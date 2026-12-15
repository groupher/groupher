import 'fake-indexeddb/auto'
import { describe, expect, it, vi } from 'vitest'

import { browserGraphQLRequest } from '~/graphql/client'
import WallpaperS from '~/unit/DsbThread/Appearance/Wallpaper/schema'
import { FIELD } from '~/unit/DsbThread/constant'
import SettingsSchema from '~/unit/DsbThread/schema/settings'
import { updateDashboardPagiMode } from '~/unit/DsbThread/schema/settings'

import { retryDashboardIntent } from './dashboardRecovery'
import { schemaForDashboardField } from './dashboardRecoveryExecutor'
import { createCmdIntentRepository } from './repository'

vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: vi.fn() }))

const databaseName = (name: string): string =>
  `cmd-dashboard-recovery-test-${name}-${crypto.randomUUID()}`
const browserGraphQLRequestMock = browserGraphQLRequest as unknown as ReturnType<typeof vi.fn>

describe('retryDashboardIntent', () => {
  it('re-sends the persisted commandId and original input, including the first revision', async () => {
    const repository = createCmdIntentRepository({ databaseName: databaseName('retry') })
    const commandId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
    // The exact GraphQL variables persisted at first send, including the
    // revision anchor that a retry must reproduce verbatim (P1-1).
    const params = { community: 'home', baseInfo: { title: 'Original' }, expectedRevision: 7 }
    const firstAttemptAt = Date.now() - 1000

    const persisted = await repository.put({
      commandId,
      accountScope: 'user:alice',
      operation: 'dashboard.update_section',
      targetKey: 'community:home',
      target: { community: 'home' },
      input: { field: FIELD.BASE_INFO, params },
      schemaVersion: 1,
      status: 'unknown',
      createdAt: firstAttemptAt,
      firstAttemptAt,
      attemptId: null,
      attemptedAt: null,
      expiredAt: null,
      reason: 'transport_unknown',
    })
    expect(persisted).toBe(true)

    browserGraphQLRequestMock.mockResolvedValue({ updateDashboardBaseInfo: { title: 'Original' } })

    const { signal } = new AbortController()
    const result = await retryDashboardIntent('user:alice', commandId, { repository, signal })

    expect(result).not.toBeNull()
    // The retry must carry the original commandId and the original params —
    // never the editor's current draft — so the server sees the same logical
    // intent and returns the first result instead of writing again.
    expect(browserGraphQLRequestMock).toHaveBeenCalledWith(
      SettingsSchema.updateDashboardBaseInfo,
      {
        ...params,
        commandId,
      },
      { signal, accountScope: 'user:alice' },
    )
  })

  it('refuses to retry an intent that is no longer retryable', async () => {
    const repository = createCmdIntentRepository({ databaseName: databaseName('terminal') })
    const commandId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
    const firstAttemptAt = Date.now() - 1000
    await repository.put({
      commandId,
      accountScope: 'user:alice',
      operation: 'dashboard.update_section',
      targetKey: 'community:home',
      target: { community: 'home' },
      input: { field: FIELD.BASE_INFO, params: { community: 'home' } },
      schemaVersion: 1,
      status: 'unknown',
      createdAt: firstAttemptAt,
      firstAttemptAt,
      attemptId: null,
      attemptedAt: null,
      expiredAt: null,
      reason: 'command_id_conflict',
    })

    const result = await retryDashboardIntent('user:alice', commandId, { repository })

    expect(result).toBeNull()
    expect(browserGraphQLRequestMock).not.toHaveBeenCalled()
  })
})

describe('schemaForDashboardField', () => {
  it('maps the pagination and wallpaper writes, which bypass useDsbFieldSave', () => {
    expect(schemaForDashboardField('pagi_mode')).toBe(updateDashboardPagiMode)
    expect(schemaForDashboardField('content_shadow')).toBe(WallpaperS.updateDashboardContentShadow)
  })

  it('still maps the regular fields and rejects unknown ones', () => {
    expect(schemaForDashboardField(FIELD.ENABLE)).toBe(SettingsSchema.updateDashboardEnable)
    expect(schemaForDashboardField('not_a_field')).toBeNull()
  })
})
