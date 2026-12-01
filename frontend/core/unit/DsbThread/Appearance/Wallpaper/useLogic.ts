import { useIsMutating, useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { clone } from 'ramda'
import { createContext, use, useMemo, useRef, useState } from 'react'

import { GRADIENT_PALETTE, GRADIENT_WALLPAPER, WALLPAPER_TYPE } from '~/const/wallpaper'
import { browserGraphQLRequest } from '~/graphql/client'
import useFullWallpaper from '~/hooks/useFullWallpaper'
import useTheme from '~/hooks/useTheme'
import useTrans from '~/hooks/useTrans'
import { normalizeSignedAngle } from '~/lib/angle'
import {
  applyGradientPalette,
  composeGradientRecipeForRenderer,
  DEFAULT_WALLPAPER_TEXTURE_INTENSITY,
  GRADIENT_RENDERER,
  isMeshGradientRecipe,
} from '~/lib/wallpaperMesh'
import type { TGradientRecipe, TGradientRenderer } from '~/lib/wallpaperMesh'
import {
  dsbKeys,
  dsbMutationKeys,
  wallpaperKeys,
  wallpaperMutationKeys,
  wallpaperQueries,
} from '~/query'
import { invalidate, QueryInvalidation } from '~/query/invalidation'
import { runCmdIntent } from '~/query/mutation/cmdIntent'
import type { TDsb, TParsedWallpaper, TWallpaperData, TWallpaperType } from '~/spec'
import useAccountRequest from '~/stores/account/useAccountRequest'
import { writeDemoFields } from '~/stores/dsbShell/demoFields'
import { useDsbShellSession } from '~/stores/dsbShell/hooks'
import useDsbShell, { useDsbShellStore } from '~/stores/dsbShell/hooks'
import { writeDemoWallpaper } from '~/stores/wallpaper/demo'
import {
  getWallpaperThemeSavablePatch,
  pickWallpaperThemeState,
  toWallpaperThemePatch,
} from '~/stores/wallpaper/helper'
import useWallpaperDomain, { useWallpaperStore } from '~/stores/wallpaper/hooks'
import type { TWallpaperPatch, TWallpaperThemeState } from '~/stores/wallpaper/spec'
import { toast } from '~/ui/Toaster'
import { extractErrorMessage } from '~/unit/DsbThread/AssetsHub/helper'
import { dashboardSaveError } from '~/unit/DsbThread/saveError'

import { TAB } from './constant'
import { executeWallpaperPublish } from './publishExecutor'
import { buildWallpaperPublishPlan } from './publishPlan'
import { updatePublishedWallpaperVersion } from './queryCache'
import { resolveWallpaperCommandId, type TPendingWallpaperSave } from './requestCoordinator'
import { executeAppearanceSave } from './saveCoordinator'
import WallpaperS from './schema'
import type { TTab } from './spec'
import useWallpaperPreview, { type TWallpaperPreviewPatch } from './useWallpaperPreview'

const getInitialTab = (type: TWallpaperType): TTab => {
  switch (type) {
    case WALLPAPER_TYPE.PATTERN: {
      return TAB.PICTURES
    }
    case WALLPAPER_TYPE.UPLOAD: {
      return TAB.UPLOAD
    }
    default: {
      return TAB.GRADIENT
    }
  }
}

type TWallpaperSaveRequest = {
  community: string
  demoMode: boolean
  baseVersion: number
  commandId: string
  submitted: TWallpaperPatch
  theme: 'light' | 'dark'
}

const graphqlErrorCode = (error: unknown): string | undefined => {
  if (!error || typeof error !== 'object' || !('errors' in error)) return undefined
  const errors = error.errors
  if (!Array.isArray(errors)) return undefined
  const code = errors.find(
    (item) =>
      item &&
      typeof item === 'object' &&
      'extensions' in item &&
      item.extensions &&
      typeof item.extensions === 'object' &&
      'code' in item.extensions,
  )
  return code && typeof code === 'object' && 'extensions' in code
    ? String((code.extensions as { code?: unknown }).code)
    : undefined
}

export type TWallpaperLogic = {
  tab: TTab
  loading: boolean
  // derived
  getWallpaper: () => TWallpaperData
  isTouched: boolean
  // actions
  rollbackWallpaper: () => void
  onSave: () => void

  changeTab: (tab: TTab) => void
  changeAngle: (angle: number) => void
  removeWallpaper: () => void
  changeGradientWallpaper: (source: string) => void
  changeGradientRecipe: (gradient: TGradientRecipe) => void
  changeGradientRenderer: (renderer: TGradientRenderer) => void
  changePatternId: (patternId: string) => void
  changePatternTone: (patternTone: TWallpaperThemeState['pattern']['tone']) => void
  changePatternWallpaper: (source: string) => void
  changeWallpaperType: (type: TWallpaperType) => void
  togglePattern: (enabled: boolean) => void
  toggleTexture: (enabled: boolean) => void
  changeBlurIntensity: (blurIntensity: number) => void
  changePatternIntensity: (patternIntensity: number) => void
  toggleShadow: (enabled: boolean) => void
  changeBrightness: (brightness: number) => void
  changeSaturation: (saturation: number) => void
  changeTexture: (texture: TWallpaperThemeState['texture']) => void
  previewWallpaper: (patch: TWallpaperPreviewPatch) => void
  scheduleWallpaperPreview: (patch: TWallpaperPreviewPatch) => void
  flushWallpaperDraft: () => void
  clearPendingWallpaperDraft: () => void
  clearWallpaperPreview: () => void
}

export const LogicContext = createContext<TWallpaperLogic | null>(null)
LogicContext.displayName = 'WallpaperLogic'

const RADIAL_DEFAULT_CENTER_DISTANCE = 0.22

const radialCenterFromAngle = (
  angle: number,
  center: { x: number; y: number },
): { x: number; y: number } => {
  // Radial gradients reuse angle as focal-point direction. Keep the
  // existing center distance so the preset shape stays intact while rotating.
  const currentDistance = Math.hypot(center.x - 0.5, center.y - 0.5)
  const distance = currentDistance > 0.001 ? currentDistance : RADIAL_DEFAULT_CENTER_DISTANCE
  const rad = (normalizeSignedAngle(angle) * Math.PI) / 180

  return {
    x: 0.5 + Math.sin(rad) * distance,
    y: 0.5 - Math.cos(rad) * distance,
  }
}

/**
 * Compose the patch for switching the active wallpaper gradient preset.
 *
 * In gradient mode it preserves the current renderer/shape and only applies the
 * new palette. From non-gradient modes it starts from the catalog recipe.
 *
 * @example
 * const patch = composeGradientWallpaperPatch(wallpaperState, 'stone_green')
 */
export const composeGradientWallpaperPatch = (
  wallpaper: Pick<TWallpaperThemeState, 'type' | 'gradient'>,
  source: string,
): Pick<TWallpaperThemeState, 'source' | 'type' | 'gradient'> => {
  const palette = GRADIENT_PALETTE[source] ?? GRADIENT_PALETTE.amber_mauve
  const initialGradient = GRADIENT_WALLPAPER[source] ?? GRADIENT_WALLPAPER.amber_mauve
  const gradient =
    wallpaper.type === WALLPAPER_TYPE.GRADIENT && wallpaper.gradient
      ? applyGradientPalette(wallpaper.gradient, palette)
      : composeGradientRecipeForRenderer(initialGradient, GRADIENT_RENDERER.LINEAR)

  return {
    source,
    type: WALLPAPER_TYPE.GRADIENT,
    gradient,
  }
}

/** Exposes logic value state and actions through the shared React hook boundary. */
export function useLogicValue(): TWallpaperLogic {
  const wallpaper$ = useWallpaperDomain()
  const liveWallpaper$ = useWallpaperStore()
  const dsb$ = useDsbShell()
  const liveDsb$ = useDsbShellStore()
  const { community, demoMode } = useDsbShellSession()
  const accountRequest = useAccountRequest()
  const { getWallpaper: getWallpaperBase } = useFullWallpaper()
  const { isDarkTheme } = useTheme()
  const { t } = useTrans()
  const queryClient = useQueryClient()
  const { data: wallpaperConfig } = useQuery(wallpaperQueries.slug(community))
  const wallpaperStateVersion = wallpaperConfig?.wallpaper?.version ?? 0
  const pendingSaveRef = useRef<TPendingWallpaperSave | null>(null)
  const savePlanRef = useRef<{
    hasWallpaper: boolean
    hasShadow: boolean
    wallpaperDone: boolean
    shadowDone: boolean
  } | null>(null)

  const markSaveLaneComplete = (lane: 'wallpaper' | 'shadow'): void => {
    const plan = savePlanRef.current
    if (!plan) return

    const next = {
      ...plan,
      ...(lane === 'wallpaper' ? { wallpaperDone: true } : { shadowDone: true }),
    }
    savePlanRef.current = next

    const wallpaperComplete = !next.hasWallpaper || next.wallpaperDone
    const shadowComplete = !next.hasShadow || next.shadowDone
    if (wallpaperComplete && shadowComplete) {
      toast(t('dsb.appearance.saved'), 'success')
      savePlanRef.current = null
    }
  }

  const [tab, setTab] = useState<TTab>(() =>
    getInitialTab(pickWallpaperThemeState(wallpaper$, isDarkTheme).type),
  )
  const wallpaperState = useMemo(
    () => pickWallpaperThemeState(wallpaper$, isDarkTheme),
    [isDarkTheme, wallpaper$.light, wallpaper$.dark],
  )
  const {
    previewWallpaper,
    scheduleWallpaperPreview,
    flushWallpaperDraft: flushWallpaperDraftPreview,
    clearPendingWallpaperDraft,
    clearWallpaperPreview: clearWallpaperPreviewBase,
  } = useWallpaperPreview({
    state: wallpaperState,
    onCommit: (patch) => liveWallpaper$.commit(toWallpaperThemePatch(patch, isDarkTheme)),
  })
  const isTouched = useMemo((): boolean => {
    const theme: 'light' | 'dark' = isDarkTheme ? 'dark' : 'light'
    return (
      Object.keys(getWallpaperThemeSavablePatch(wallpaper$, theme)).length > 0 ||
      dsb$.isTouched('contentShadow')
    )
  }, [
    dsb$.contentShadow,
    dsb$.touchedFields,
    isDarkTheme,
    wallpaper$.dark,
    wallpaper$.light,
    wallpaper$.original,
  ])

  const wallpaperMutation = useMutation({
    mutationKey: wallpaperMutationKeys.publish(community),
    mutationFn: async ({
      community,
      demoMode: requestDemoMode,
      baseVersion,
      commandId,
      submitted,
      theme,
    }: TWallpaperSaveRequest) => {
      if (requestDemoMode) {
        writeDemoWallpaper(community, submitted)
        return { result: null, submitted }
      }

      const plan = buildWallpaperPublishPlan({
        baseVersion,
        community,
        reuseCommandId: commandId,
        theme,
        wallpaper: clone(liveWallpaper$[theme]),
      })
      const result = await executeWallpaperPublish(plan, commandId)
      if (!result) throw new Error('WALLPAPER_PUBLISH_EMPTY_RESPONSE')
      return { result, submitted }
    },
    onSuccess: ({ result, submitted }, { community, demoMode: requestDemoMode }) => {
      liveWallpaper$.acceptSubmitted(submitted)
      pendingSaveRef.current = null
      if (!requestDemoMode && result) {
        queryClient.setQueryData<TParsedWallpaper>(wallpaperKeys.slug(community), (current) =>
          updatePublishedWallpaperVersion(current, result.version),
        )
        void invalidate(queryClient, [
          QueryInvalidation.community.wallpaper(community),
          QueryInvalidation.community.wallpaperEditor(community),
        ])
      }
      markSaveLaneComplete('wallpaper')
    },
    onError: (err, request) => {
      console.error('## wallpaper publish error: ', err)
      if (
        !request.demoMode &&
        (graphqlErrorCode(err) === '5702' || graphqlErrorCode(err) === '5708')
      ) {
        void invalidate(queryClient, QueryInvalidation.community.wallpaper(request.community))
          .then(() => queryClient.fetchQuery(wallpaperQueries.slug(request.community)))
          .catch(() => undefined)
      }
      toast(extractErrorMessage(err), 'error')
    },
  })

  const contentShadowMutation = useMutation({
    mutationKey: dsbMutationKeys.contentShadow(community),
    mutationFn: async (plan: { community: string; enabled: boolean; demoMode: boolean }) => {
      if (plan.demoMode) {
        writeDemoFields(plan.community, { contentShadow: plan.enabled })
        return { contentShadow: plan.enabled, signal: undefined }
      }

      const { accountScope, signal } = accountRequest()

      const params = { community: plan.community, enabled: plan.enabled }
      const saved = await runCmdIntent({
        accountScope,
        signal,
        operation: 'dashboard.update_section',
        targetKey: `community:${plan.community}`,
        target: { community: plan.community },
        input: { field: 'content_shadow', params },
        executor: async (intent) => {
          const { params: persisted } = intent.input as { params: typeof params }
          const result = await browserGraphQLRequest(
            WallpaperS.updateDashboardContentShadow,
            {
              ...persisted,
              commandId: intent.commandId,
            },
            { signal, accountScope },
          )
          const saved = result.updateDashboardContentShadow
          if (!saved) throw new Error('DASHBOARD_CONTENT_SHADOW_UPDATE_EMPTY_RESPONSE')
          return saved
        },
      })
      return { ...saved, signal }
    },
    onSuccess: ({ contentShadow, signal }, { community, enabled, demoMode: requestDemoMode }) => {
      if (signal?.aborted) return
      const confirmed = contentShadow ?? enabled
      liveDsb$.reconcile({
        fields: ['contentShadow'],
        submitted: { contentShadow: enabled },
        confirmed: { contentShadow: confirmed },
      })
      if (!requestDemoMode) {
        queryClient.setQueryData<TDsb>(dsbKeys.slug(community), (current) =>
          current ? { ...current, contentShadow: confirmed } : current,
        )
        void invalidate(queryClient, [
          QueryInvalidation.community.dashboard(community),
          QueryInvalidation.community.wallpaperEditor(community),
        ])
      }
      markSaveLaneComplete('shadow')
    },
    onError: (err) => {
      const message = dashboardSaveError(err, t, extractErrorMessage)
      if (message) toast(message, 'error')
    },
  })

  const getWallpaper = (): TWallpaperData => ({
    ...getWallpaperBase(),
    contentShadow: dsb$.contentShadow,
  })

  const commitWallpaperPatch = (patch: Partial<TWallpaperThemeState>): void => {
    flushWallpaperDraft()
    clearWallpaperPreview()
    liveWallpaper$.commit(toWallpaperThemePatch(patch, isDarkTheme))
  }

  const rollbackWallpaper = (): void => {
    clearPendingWallpaperDraft()
    clearWallpaperPreview()
    liveWallpaper$.commit({ ...liveWallpaper$.original })
    liveDsb$.rollback(['contentShadow'])
  }

  const onSave = (): void => {
    flushWallpaperDraft()
    clearWallpaperPreview()
    const theme = isDarkTheme ? 'dark' : 'light'
    const submittedTheme = clone(getWallpaperThemeSavablePatch(liveWallpaper$, theme))
    const submitted = { [theme]: submittedTheme } as TWallpaperPatch
    const hasWallpaperChanges = Object.keys(submittedTheme).length > 0
    const hasShadowChanges = dsb$.isTouched('contentShadow')
    if (!hasWallpaperChanges && !hasShadowChanges) return
    savePlanRef.current = {
      hasShadow: hasShadowChanges,
      hasWallpaper: hasWallpaperChanges,
      shadowDone: false,
      wallpaperDone: false,
    }

    const wallpaperFingerprint = JSON.stringify({
      baseVersion: wallpaperStateVersion,
      community,
      submitted,
      theme,
    })
    let shadowSignal: AbortSignal | undefined
    void executeAppearanceSave({
      contentShadow: hasShadowChanges
        ? async () => {
            const result = await contentShadowMutation.mutateAsync({
              community,
              demoMode,
              enabled: dsb$.contentShadow,
            })
            shadowSignal = result.signal
          }
        : undefined,
      wallpaper: hasWallpaperChanges
        ? async () => {
            if (shadowSignal?.aborted) return
            const pending = resolveWallpaperCommandId({
              fingerprint: wallpaperFingerprint,
              pending: pendingSaveRef.current,
            })
            pendingSaveRef.current = pending
            await wallpaperMutation.mutateAsync({
              baseVersion: wallpaperStateVersion,
              community,
              demoMode,
              commandId: pending.commandId,
              submitted,
              theme,
            })
          }
        : undefined,
    }).catch(() => undefined)
  }

  const changeTab = (tab: TTab): void => setTab(tab)
  const applyAngleChange = (nextAngle: number): void => {
    if (wallpaperState.gradient?.renderer === GRADIENT_RENDERER.LINEAR) {
      scheduleWallpaperPreview({ gradient: { angle: nextAngle } })
      return
    }

    if (wallpaperState.gradient && isMeshGradientRecipe(wallpaperState.gradient)) {
      scheduleWallpaperPreview({ gradient: { angle: nextAngle } })
      return
    }

    if (wallpaperState.gradient?.renderer === GRADIENT_RENDERER.RADIAL) {
      scheduleWallpaperPreview({
        gradient: {
          ...wallpaperState.gradient,
          center: radialCenterFromAngle(nextAngle, wallpaperState.gradient.center),
        },
      })
      return
    }

    if (wallpaperState.gradient) return

    const fallback = GRADIENT_WALLPAPER.amber_mauve
    scheduleWallpaperPreview({ gradient: { ...fallback, angle: nextAngle } })
  }
  const clearWallpaperPreview = (): void => clearWallpaperPreviewBase()
  const changeAngle = (angle: number): void => applyAngleChange(normalizeSignedAngle(angle))
  const flushWallpaperDraft = (): void => flushWallpaperDraftPreview()
  const removeWallpaper = (): void => {
    clearPendingWallpaperDraft()
    clearWallpaperPreview()
    liveWallpaper$.commit(
      toWallpaperThemePatch({ source: '', type: WALLPAPER_TYPE.NONE }, isDarkTheme),
    )
  }
  const changeGradientWallpaper = (source: string): void =>
    commitWallpaperPatch(composeGradientWallpaperPatch(wallpaperState, source))
  const changeGradientRecipe = (gradient: TGradientRecipe): void =>
    commitWallpaperPatch({
      source: gradient.preset,
      type: WALLPAPER_TYPE.GRADIENT,
      gradient,
    })
  const changeGradientRenderer = (renderer: TGradientRenderer): void => {
    const gradient = wallpaperState.gradient ?? GRADIENT_WALLPAPER.amber_mauve

    commitWallpaperPatch({
      source: gradient.preset,
      type: WALLPAPER_TYPE.GRADIENT,
      gradient: composeGradientRecipeForRenderer(gradient, renderer),
    })
  }
  const changePatternId = (patternId: string): void =>
    commitWallpaperPatch({
      pattern: { ...wallpaperState.pattern, id: patternId, enabled: true },
    })
  const changePatternTone = (patternTone: TWallpaperThemeState['pattern']['tone']): void =>
    commitWallpaperPatch({
      pattern: { ...wallpaperState.pattern, tone: patternTone },
    })
  const changePatternWallpaper = (source: string): void =>
    commitWallpaperPatch({ source, type: WALLPAPER_TYPE.PATTERN })

  const changeWallpaperType = (type: TWallpaperType): void => {
    commitWallpaperPatch({ type })
  }

  const togglePattern = (enabled: boolean): void =>
    commitWallpaperPatch({ pattern: { ...wallpaperState.pattern, enabled } })
  const toggleTexture = (enabled: boolean): void => {
    const texture =
      enabled && wallpaperState.texture.intensity === 0
        ? {
            ...wallpaperState.texture,
            intensity: DEFAULT_WALLPAPER_TEXTURE_INTENSITY,
          }
        : wallpaperState.texture

    commitWallpaperPatch({ texture: { ...texture, enabled } })
  }
  const changeBlurIntensity = (blurIntensity: number): void =>
    scheduleWallpaperPreview({ effect: { blurIntensity } })
  const changePatternIntensity = (patternIntensity: number): void =>
    scheduleWallpaperPreview({
      pattern: { intensity: patternIntensity },
    })
  const toggleShadow = (enabled: boolean): void => {
    flushWallpaperDraft()
    clearWallpaperPreview()
    liveDsb$.edit('contentShadow', enabled)
  }
  const changeBrightness = (brightness: number): void =>
    scheduleWallpaperPreview({ effect: { brightness } })
  const changeSaturation = (saturation: number): void =>
    scheduleWallpaperPreview({ effect: { saturation } })
  const changeTexture = (texture: TWallpaperThemeState['texture']): void =>
    scheduleWallpaperPreview({ texture })

  const isWallpaperSaving =
    useIsMutating({ mutationKey: wallpaperMutationKeys.publish(community) }) > 0
  const isContentShadowSaving =
    useIsMutating({ mutationKey: dsbMutationKeys.contentShadow(community) }) > 0

  return {
    tab,
    loading: isWallpaperSaving || isContentShadowSaving,
    // drive
    getWallpaper,
    isTouched,
    //actions
    rollbackWallpaper,
    onSave,
    changeTab,
    changeAngle,
    removeWallpaper,
    changeGradientWallpaper,
    changeGradientRecipe,
    changeGradientRenderer,
    changePatternId,
    changePatternTone,
    changePatternWallpaper,
    changeWallpaperType,
    togglePattern,
    toggleTexture,
    changeBlurIntensity,
    changePatternIntensity,
    toggleShadow,
    changeBrightness,
    changeSaturation,
    changeTexture,
    previewWallpaper,
    scheduleWallpaperPreview,
    flushWallpaperDraft,
    clearPendingWallpaperDraft,
    clearWallpaperPreview,
  }
}

/** Exposes logic state and actions through the shared React hook boundary. */
export default function useLogic(): TWallpaperLogic {
  const value = use(LogicContext)
  if (!value) throw new Error('useLogic must be used within LogicProvider')

  return value
}
