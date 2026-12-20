import type { ResultOf, VariablesOf } from '@graphql-typed-document-node/core'
import { queryOptions } from '@tanstack/react-query'

import { browserGraphQLRequest } from '~/graphql/client'
import wallpaperDocument from '~/unit/DsbThread/Appearance/Wallpaper/schema'

export type TWallpaperEditorData = ResultOf<typeof wallpaperDocument.wallpaperEditor>

type TWallpaperEditorSeed = () => TWallpaperEditorData | Promise<TWallpaperEditorData>

export const wallpaperEditorKeys = {
  slug: (community: string, accountScope: string) =>
    ['viewer', accountScope, 'wallpaper-editor', community] as const,
  matchesCommunity: (queryKey: readonly unknown[], community: string) =>
    queryKey[0] === 'viewer' && queryKey[2] === 'wallpaper-editor' && queryKey[3] === community,
}

const fetchWallpaperEditor = (
  community: string,
  accountScope: string,
): Promise<TWallpaperEditorData> =>
  browserGraphQLRequest<
    TWallpaperEditorData,
    VariablesOf<typeof wallpaperDocument.wallpaperEditor>
  >(wallpaperDocument.wallpaperEditor, { community }, { accountScope })

const slug = (community: string, accountScope: string, seed?: TWallpaperEditorSeed) =>
  queryOptions({
    queryKey: wallpaperEditorKeys.slug(community, accountScope),
    queryFn: async (): Promise<TWallpaperEditorData> =>
      seed ? seed() : fetchWallpaperEditor(community, accountScope),
    enabled: !!community && !!accountScope,
    staleTime: 60_000,
  })

export const wallpaperEditorQueries = { slug }
