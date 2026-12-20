import type { ResultOf } from '@graphql-typed-document-node/core'
import { AUTH_ERROR } from '@groupher/contracts/auth'
import { createServerFn } from '@tanstack/react-start'
import { serializeGraphQLError } from '@workspace/utils/graphql-error'

import { parseDashboard, parseWallpaper } from '~/lib/ssr/parse'
import { serializeCommunityThemePresetCss } from '~/lib/theme'
import { community as communityQuery } from '~/schemas/pages/community'
import type { TCommunity, TDsb } from '~/spec'
import wallpaperDocument from '~/unit/DsbThread/Appearance/Wallpaper/schema'

import { fetchGraphQL, getAuthToken, setPrivateCacheHeader } from './graphql'

type TLoadCommunityInput = {
  community: string
  lang?: string
  mode?: string
}

const parseInput = (data: TLoadCommunityInput): TLoadCommunityInput => {
  if (!data.community) throw new Error('A community is required to load Workspace.')

  return data
}

const makeOverview = (community: TCommunity) => ({
  views: community.views || 0,
  subscribersCount: community.subscribersCount || 0,
  postsCount: community.meta?.postsCount || 0,
  changelogsCount: community.meta?.changelogsCount || 0,
  docsCount: community.meta?.docsCount || 0,
})

export type TCommunityShell = {
  community: TCommunity
  dashboard: TDsb
  wallpaper: ReturnType<typeof parseWallpaper>
  themeCssText: string
  demoMode: boolean
}

export type TWallpaperEditorData = ResultOf<typeof wallpaperDocument.wallpaperEditor>

export const loadWallpaperEditor = createServerFn({ method: 'GET', strict: false })
  .validator((data: TLoadCommunityInput & { accountScope: string }) => {
    if (!data.accountScope)
      throw new Error('A verified account is required to load the Wallpaper editor.')
    return { ...parseInput(data), accountScope: data.accountScope }
  })
  .handler(async ({ data }): Promise<TWallpaperEditorData> => {
    const token = getAuthToken()
    setPrivateCacheHeader()
    if (!token)
      throw new Error(
        serializeGraphQLError('Sign in to access the Wallpaper editor.', AUTH_ERROR.TOKEN_MISSING),
      )

    const result = await fetchGraphQL<TWallpaperEditorData>(
      wallpaperDocument.wallpaperEditor,
      { community: data.community },
      token,
      data.accountScope,
    )

    if (!result.data?.community) throw new Error('Community was not found.')
    return result.data
  })

export const loadCommunity = createServerFn({ method: 'GET', strict: false })
  .validator(parseInput)
  .handler(async ({ data }): Promise<TCommunityShell> => {
    const token = getAuthToken()
    const userHasLogin = Boolean(token)
    const isDemoMode = data.community === 'home' && data.mode === 'demo'

    setPrivateCacheHeader()

    const communityResult = await fetchGraphQL<ResultOf<typeof communityQuery>>(
      communityQuery,
      { incViews: false, slug: data.community, userHasLogin },
      token,
    )
    const community = communityResult.data?.community as unknown as TCommunity | null | undefined
    if (!community) {
      const detail = communityResult.errors?.[0]?.message || 'Community was not found.'
      throw new Error(detail)
    }

    const dashboard = {
      ...parseDashboard(community),
      overview: makeOverview(community),
    }

    return {
      community,
      dashboard,
      wallpaper: parseWallpaper(community),
      themeCssText: serializeCommunityThemePresetCss(dashboard.themeTokens),
      demoMode: isDemoMode,
    }
  })
