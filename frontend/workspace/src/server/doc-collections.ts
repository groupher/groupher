import { createServerFn } from '@tanstack/react-start'

import { docsCollections } from '~/schemas/pages/doc'

import { fetchGraphQL, getAuthToken, setPrivateCacheHeader } from './graphql'

export const loadDocCollections = createServerFn({ method: 'GET', strict: false })
  .validator((data: { community: string; collection?: string }) => data)
  .handler(async ({ data }) => {
    setPrivateCacheHeader()
    const result = await fetchGraphQL(
      docsCollections,
      { community: data.community },
      getAuthToken(),
    )
    const catalog = result.data?.docsCollections
    if (!catalog) return null

    const selected = catalog.collections.find((item) =>
      data.collection === undefined
        ? item.id === catalog.defaultCollectionId
        : item.slug === data.collection,
    )
    if (!selected) return null

    return {
      collectionId: selected.id,
      slug: selected.slug,
      defaultCollectionId: catalog.defaultCollectionId,
      collections: catalog.collections,
    }
  })
