import type { DocumentNode } from 'graphql'

import { browserGraphQLRequest } from '~/graphql/client'
import type { TThemePreset, TThread } from '~/spec'
import * as ThemeS from '~/unit/DsbThread/Appearance/Theme/schema'
import WallpaperS from '~/unit/DsbThread/Appearance/Wallpaper/schema'
import { FIELD, LAYOUT_FIELD } from '~/unit/DsbThread/constant'
import AppearanceSchema from '~/unit/DsbThread/schema/appearance'
import SettingsSchema, { updateDashboardPagiMode } from '~/unit/DsbThread/schema/settings'
import TagsS from '~/unit/DsbThread/schema/tags'

import {
  cmdIntentRepository,
  isCmdIntentRetryable,
  recoverAccountIntents,
  retryCmdIntent,
} from './index'
import type {
  TCmdIntent,
  TCmdIntentExecutor,
  TCmdIntentOptions,
  TCmdIntentSendResult,
} from './index'

/** The four receipt-backed Dashboard/community commands migrated in batch 2a. */
export const DASHBOARD_INTENT_OPERATIONS: ReadonlySet<string> = new Set([
  'dashboard.update_section',
  'dashboard.save_custom_theme_preset',
  'dashboard.select_theme_preset',
  'tags.reindex_across_groups',
])

const LAYOUT_FIELD_VALUES: ReadonlySet<string> = new Set(Object.values(LAYOUT_FIELD))

/**
 * Resolves the GraphQL document a persisted Dashboard field intent must be
 * re-sent through. Unknown fields (e.g. pagi_mode, which the frontend does not
 * drive through `useDsbFieldSave`) yield null so the caller refuses to retry.
 */
export const schemaForDashboardField = (field: string): DocumentNode | null => {
  if (field === FIELD.BROADCAST_ENABLE || LAYOUT_FIELD_VALUES.has(field)) {
    return AppearanceSchema.updateDashboardLayout
  }
  switch (field) {
    case FIELD.ENABLE:
      return SettingsSchema.updateDashboardEnable
    case FIELD.BASE_INFO:
      return SettingsSchema.updateDashboardBaseInfo
    case FIELD.NAME_ALIAS:
      return SettingsSchema.updateDashboardNameAlias
    case FIELD.DOC_FAQ:
      return SettingsSchema.updateDashboardDocFaq
    case FIELD.MEDIA_REPORTS:
      return SettingsSchema.updateDashboardMediaReports
    case FIELD.THIRD_PARTY_ANALYTICS:
      return SettingsSchema.updateDashboardThirdPartyAnalytics
    case FIELD.HEADER_LINKS:
      return SettingsSchema.updateDashboardHeaderLinks
    case FIELD.FOOTER_LINKS:
      return SettingsSchema.updateDashboardFooterLinks
    case FIELD.FOOTER_ONELINE_LINKS:
      return SettingsSchema.updateDashboardFooterOnelineLinks
    case FIELD.SOCIAL_LINKS:
      return SettingsSchema.updateDashboardSocialLinks
    // The pagination page and the wallpaper page drive these two writes
    // directly (outside `useDsbFieldSave`), so recovery must know their schemas.
    case 'pagi_mode':
      return updateDashboardPagiMode
    case 'content_shadow':
      return WallpaperS.updateDashboardContentShadow
    default:
      return null
  }
}

type TCommunity = string

/** Rebuilds the executor that re-sends a persisted Dashboard intent's original request. */
const executorForIntent = (
  intent: TCmdIntent,
  signal?: AbortSignal,
): TCmdIntentExecutor<unknown> | null => {
  const community = (intent.target as { community?: TCommunity } | undefined)?.community
  if (typeof community !== 'string') return null

  switch (intent.operation) {
    case 'dashboard.update_section': {
      return (persisted) => {
        const { field, params } = persisted.input as {
          field: string
          params: Record<string, unknown>
        }
        const schema = schemaForDashboardField(field)
        if (!schema) throw new Error(`cmdIntent: unknown dashboard field "${field}"`)
        return browserGraphQLRequest(
          schema,
          { ...params, commandId: persisted.commandId },
          { signal, accountScope: persisted.accountScope },
        )
      }
    }
    case 'dashboard.save_custom_theme_preset': {
      return (persisted) => {
        const { themePreset, themePresetBase, themeOverwrite } = persisted.input as {
          themePreset: TThemePreset
          themePresetBase: TThemePreset
          themeOverwrite: string
        }
        return browserGraphQLRequest(
          ThemeS.saveCustomThemePreset,
          {
            community,
            commandId: persisted.commandId,
            themePreset,
            themePresetBase,
            themeOverwrite,
          },
          { signal, accountScope: persisted.accountScope },
        )
      }
    }
    case 'dashboard.select_theme_preset': {
      return (persisted) => {
        const { themePreset } = persisted.input as { themePreset: TThemePreset }
        return browserGraphQLRequest(
          ThemeS.selectThemePreset,
          {
            community,
            commandId: persisted.commandId,
            themePreset,
          },
          { signal, accountScope: persisted.accountScope },
        )
      }
    }
    case 'tags.reindex_across_groups': {
      return (persisted) => {
        const { thread, tags } = persisted.input as {
          thread: TThread
          tags: Array<{ id: string | number; groupId: string | number; index: number }>
        }
        return browserGraphQLRequest(
          TagsS.reindexCommunityTags,
          {
            community,
            thread,
            tags,
            commandId: persisted.commandId,
          },
          { signal, accountScope: persisted.accountScope },
        )
      }
    }
    default:
      return null
  }
}

/**
 * Re-sends a persisted Dashboard intent with its original commandId and input.
 * Returns null when the intent is not retryable, not owned by the account, or
 * cannot be rebuilt (unknown field/operation).
 */
export const retryDashboardIntent = async (
  accountScope: string,
  commandId: string,
  options: TCmdIntentOptions = {},
): Promise<TCmdIntentSendResult<unknown> | null> => {
  const repository = options.repository || cmdIntentRepository
  const intent = await repository.get(commandId)
  if (!intent || intent.accountScope !== accountScope) return null
  if (!isCmdIntentRetryable(intent)) return null
  const executor = executorForIntent(intent, options.signal)
  if (!executor) return null
  return retryCmdIntent(commandId, accountScope, executor, options)
}

/**
 * Lists this account's Dashboard/community intents for one community that are
 * still part of the recovery set (`unknown` or never-sent `pending`). Callers
 * split retryable vs. parked-only entries with `isCmdIntentRetryable`.
 *
 * Flips expired `sending` leases first (`recoverAccountIntents`), so a sibling
 * tab's crashed attempt becomes visible here once its lease expires — the
 * lease-expiry timer would otherwise have nothing left to schedule.
 */
export const findDashboardIntents = async (
  accountScope: string,
  community: string,
  options: TCmdIntentOptions = {},
): Promise<TCmdIntent[]> => {
  const intents = await recoverAccountIntents(accountScope, options)
  return intents.filter(
    (intent) =>
      DASHBOARD_INTENT_OPERATIONS.has(intent.operation) &&
      (intent.target as { community?: string } | undefined)?.community === community,
  )
}
