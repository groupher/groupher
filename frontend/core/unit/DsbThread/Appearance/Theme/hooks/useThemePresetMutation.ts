import {
  useIsMutating,
  useMutation as useTanStackMutation,
  useQueryClient,
} from '@tanstack/react-query'
import { clone } from 'ramda'

import { DEFAULT_THEME_PRESET, THEME_PRESET } from '~/const/theme_preset'
import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import { dsbMutationKeys } from '~/query'
import { invalidate, QueryInvalidation } from '~/query/invalidation'
import { runCmdIntent } from '~/query/mutation/cmdIntent'
import type { TResolvedThemePreset, TThemePreset, TThemePresetOption } from '~/spec'
import type { TDsbFieldMap } from '~/spec'
import useAccountRequest from '~/stores/account/useAccountRequest'
import { writeDemoFields } from '~/stores/dsbShell/demoFields'
import { useDsbShellSession, useDsbShellStore } from '~/stores/dsbShell/hooks'
import type { TDsbShellStore } from '~/stores/dsbShell/spec'
import { toast } from '~/ui/Toaster'
import * as S from '~/unit/DsbThread/Appearance/Theme/schema'
import { dashboardSaveError } from '~/unit/DsbThread/saveError'

import { THEME_PRESET_STORE_FIELDS } from '../constant'
import type { TThemePresetMutationRet } from '../spec'

type TThemePresetMutationLayout = {
  themePreset: TThemePreset
  themePresetBase: TThemePreset | null
  themeTokens: TResolvedThemePreset
  themePresets: readonly TThemePresetOption[]
}

type TThemePresetMutationData = {
  saveCustomThemePreset?: {
    layout?: TThemePresetMutationLayout
  }
  selectThemePreset?: {
    layout?: TThemePresetMutationLayout
  }
}

type TThemePresetSaveVariables = {
  community: string
  demoMode: boolean
  dashboardStore: TDsbShellStore
  isCustomPreset: boolean
  submitted: Partial<TDsbFieldMap>
}

/**
 * ThemePreset-specific mutation boundary.
 *
 * Intent: persist preset selection/custom tokens through the dedicated preset
 * API while keeping generic dashboard mutations unaware of preset fields.
 *
 * Example:
 *   const { saveThemePreset, rollbackThemePreset } = useThemePresetMutation()
 *   saveThemePreset()
 */
export default function useThemePresetMutation(): TThemePresetMutationRet {
  const dashboardStore = useDsbShellStore()
  const { t } = useTrans()
  const { community, demoMode } = useDsbShellSession()
  const queryClient = useQueryClient()
  const accountRequest = useAccountRequest()
  const mutationKey = dsbMutationKeys.themeSave(community)

  const snapshot = (store: TDsbShellStore): Partial<TDsbFieldMap> => {
    const fields = {} as Partial<TDsbFieldMap>
    for (const field of THEME_PRESET_STORE_FIELDS) fields[field] = clone(store[field]) as never
    return fields
  }

  const themeMutation = useTanStackMutation({
    mutationKey,
    mutationFn: async ({
      community: targetCommunity,
      demoMode: requestDemoMode,
      dashboardStore: requestStore,
      isCustomPreset,
      submitted,
    }: TThemePresetSaveVariables) => {
      if (requestDemoMode) {
        writeDemoFields(targetCommunity, submitted)
        return {
          data: null,
          signal: undefined,
          submitted,
          community: targetCommunity,
          demoMode: requestDemoMode,
          dashboardStore: requestStore,
        }
      }

      const { accountScope, signal } = accountRequest()
      const send = async (): Promise<TThemePresetMutationData> => {
        const executor = (intent: { commandId: string; input: unknown }) =>
          isCustomPreset
            ? browserGraphQLRequest<TThemePresetMutationData>(
                S.saveCustomThemePreset,
                {
                  community: targetCommunity,
                  commandId: intent.commandId,
                  ...(intent.input as {
                    themePreset: TThemePreset
                    themePresetBase: TThemePreset | null
                    themeOverwrite: string
                  }),
                },
                { signal, accountScope },
              )
            : browserGraphQLRequest<TThemePresetMutationData>(
                S.selectThemePreset,
                {
                  community: targetCommunity,
                  commandId: intent.commandId,
                  ...(intent.input as { themePreset: TThemePreset }),
                },
                { signal, accountScope },
              )

        return runCmdIntent<TThemePresetMutationData>({
          accountScope,
          signal,
          operation: isCustomPreset
            ? 'dashboard.save_custom_theme_preset'
            : 'dashboard.select_theme_preset',
          targetKey: `community:${targetCommunity}`,
          target: { community: targetCommunity },
          input: isCustomPreset
            ? {
                themePreset: submitted.themePreset,
                themePresetBase: submitted.themePresetBase ?? DEFAULT_THEME_PRESET,
                themeOverwrite: JSON.stringify(submitted.themeOverwrite ?? {}),
              }
            : { themePreset: submitted.themePreset },
          executor,
        })
      }

      const data = await send()
      return {
        data,
        signal,
        submitted,
        community: targetCommunity,
        demoMode: requestDemoMode,
        dashboardStore: requestStore,
      }
    },
    onSuccess: ({
      data,
      signal,
      submitted,
      community: targetCommunity,
      demoMode: requestDemoMode,
      dashboardStore: requestStore,
    }) => {
      if (signal?.aborted) return
      const layout = data?.saveCustomThemePreset?.layout ?? data?.selectThemePreset?.layout
      const confirmed: Partial<TDsbFieldMap> =
        !requestDemoMode && layout
          ? {
              themePreset: layout.themePreset,
              themePresetBase: layout.themePresetBase ?? DEFAULT_THEME_PRESET,
              themeTokens: clone(layout.themeTokens),
              themePresets: clone(layout.themePresets),
              themeOverwrite: clone(submitted.themeOverwrite),
            }
          : submitted

      requestStore.reconcile({
        fields: THEME_PRESET_STORE_FIELDS,
        submitted,
        confirmed,
      })
      if (!requestDemoMode) {
        // Mutation responses never seed the dsb query cache (§140): refresh it.
        void invalidate(queryClient, QueryInvalidation.community.dashboard(targetCommunity))
      }

      toast(t('dsb.appearance.saved'))
    },
    onError: (err) => {
      // A palette save that has not been confirmed blocks a later selection:
      // the selection is persisted, but it is sent only after the save is
      // confirmed, otherwise the save would switch the active theme back.
      if ((err as { code?: string }).code === 'command_resolution_pending') {
        toast(t('dsb.pending_save.hint'), 'error')
        return
      }
      const message = dashboardSaveError(err, t)
      if (message) toast(message, 'error')
    },
  })

  const saveThemePreset = (): void => {
    // Only Custom saves sparse `themeOverwrite`; the backend merges it into
    // the dashboard's nullable Custom preset definition. Readonly presets are
    // saved by preset name and do not modify the saved Custom preset.
    const requestStore = dashboardStore
    themeMutation.mutate({
      community,
      demoMode,
      dashboardStore: requestStore,
      isCustomPreset: requestStore.themePreset === THEME_PRESET.CUSTOM,
      submitted: snapshot(requestStore),
    })
  }

  const rollbackThemePreset = (): void => {
    dashboardStore.rollback(THEME_PRESET_STORE_FIELDS)
  }

  return {
    saveThemePreset,
    rollbackThemePreset,
    isPending: useIsMutating({ mutationKey }) > 0,
    error:
      (themeMutation.variables as TThemePresetSaveVariables | undefined)?.community === community
        ? (themeMutation.error as Error | null)
        : null,
  }
}
