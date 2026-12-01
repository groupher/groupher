import { queryOptions, type QueryFunctionContext } from '@tanstack/react-query'

import { parseDashboard } from '~/lib/ssr/parse'
import type { TDsb } from '~/spec'

import { fetchCommunity } from './communitySource'

export const dsbKeys = {
  all: ['dsb'] as const,
  slug: (community: string) => [...dsbKeys.all, community] as const,
}

export const dsbMutationKeys = {
  save: (community?: string) =>
    community
      ? ([...dsbKeys.all, 'save', community] as const)
      : ([...dsbKeys.all, 'save'] as const),
  tagCreate: (community: string) => [...dsbKeys.all, 'tag', 'create', community] as const,
  tagUpdate: (community: string) => [...dsbKeys.all, 'tag', 'update', community] as const,
  tagGroupCreate: (community: string) =>
    [...dsbKeys.all, 'tag-group', 'create', community] as const,
  tagGroupUpdate: (community: string) =>
    [...dsbKeys.all, 'tag-group', 'update', community] as const,
  themeSave: (community: string) => [...dsbKeys.all, 'theme', 'save', community] as const,
  contentShadow: (community: string) => [...dsbKeys.all, 'content-shadow', community] as const,
}

type TDsbSeed = () => TDsb | Promise<TDsb>

/**
 * Monotonic per-queryKey request sequence. A response that resolves after a
 * newer request for the same key was issued is discarded in favor of the value
 * already in cache, so a stale refetch can never overwrite a fresher one
 * (doc §140 "查询层单调请求序号").
 */
const dashboardFetchOrder = new Map<string, number>()

const slug = (community: string, seed?: TDsbSeed) =>
  queryOptions({
    queryKey: dsbKeys.slug(community),
    queryFn: async ({ queryKey, client }: QueryFunctionContext): Promise<TDsb> => {
      if (seed) return seed()

      const orderKey = queryKey.join(':')
      const seq = (dashboardFetchOrder.get(orderKey) ?? 0) + 1
      dashboardFetchOrder.set(orderKey, seq)

      const data = parseDashboard(await fetchCommunity(community))
      if (dashboardFetchOrder.get(orderKey) !== seq) {
        return client.getQueryData<TDsb>(queryKey) ?? data
      }
      return data
    },
    enabled: !!community,
    meta: { hydration: 'public' },
    staleTime: 60_000,
  })

export const dsbQueries = { slug }
