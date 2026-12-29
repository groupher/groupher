import type { ResultOf, VariablesOf } from '@graphql-typed-document-node/core'
import { queryOptions } from '@tanstack/react-query'

import { browserGraphQLRequest } from '~/graphql/client'
import { WallpaperEditorDocument } from '~/graphql/generated/graphql'

export type TWallpaperEditorData = ResultOf<typeof WallpaperEditorDocument>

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
  browserGraphQLRequest<TWallpaperEditorData, VariablesOf<typeof WallpaperEditorDocument>>(
    WallpaperEditorDocument,
    { community },
    { accountScope },
  )

const slug = (community: string, accountScope: string, seed?: TWallpaperEditorSeed) =>
  queryOptions({
    queryKey: wallpaperEditorKeys.slug(community, accountScope),
    queryFn: async (): Promise<TWallpaperEditorData> =>
      seed ? seed() : fetchWallpaperEditor(community, accountScope),
    enabled: !!community && !!accountScope,
    staleTime: 60_000,
  })

export const wallpaperEditorQueries = { slug }
