import { createServerFn } from '@tanstack/react-start'

import { fetchGraphQL, getAuthToken, setPrivateCacheHeader } from './graphql'

/** Distinguish an authorized account-only page from a public 404 without serializing its content in HTML. */
export const canReadAccountPost = createServerFn({ method: 'GET' })
  .validator((input: { community: string; innerId: string }) => input)
  .handler(async ({ data }) => {
    setPrivateCacheHeader()
    const token = getAuthToken()
    if (!token) return false

    const result = await fetchGraphQL<{ post: { id: string } | null }>(
      'query AccountPostAccess($article: ArticlePathInput!) { post(article: $article) { id } }',
      { article: { ...data, thread: 'POST' } },
      token,
      { allowErrorCodes: [6008] },
    )
    return Boolean(result.data?.post?.id)
  })
