import { createServerFn } from '@tanstack/react-start'

import type { ArtimentType } from '~/lib/graphql/generated/graphql'

import { fetchGraphQL, setPrivateCacheHeader } from './graphql'

const artimentStatusQuery = `
  "Reads Artiment title, URL and body status by stable resource identity"
  query ArtimentStatus($community: String!, $locator: ArtimentStatusInput!) {
    artimentStatus(community: $community, locator: $locator) {
      type status title url
    }
  }
`

export type ArtimentStatusInput = {
  type: ArtimentType
  articleId?: string
  articleInnerId?: string
  commentInnerId?: string
}

type ArtimentStatus = {
  type: ArtimentStatusInput['type']
  status: 'READABLE' | 'UNAVAILABLE' | 'DELETED'
  title: string | null
  url: string | null
}

/** Reads a resource status without depending on MentionsGraph relationships. */
export const loadRestrictedResource = createServerFn({ method: 'GET', strict: false })
  .validator((data: { community: string; focus: ArtimentStatusInput }) => data)
  .handler(async ({ data }) => {
    setPrivateCacheHeader()
    const result = await fetchGraphQL<{ artimentStatus: ArtimentStatus | null }>(
      artimentStatusQuery,
      {
        community: data.community,
        locator: data.focus,
      },
    ).catch(() => null)

    const status = result?.data?.artimentStatus
    return status?.status !== 'READABLE' ? (status ?? null) : null
  })
