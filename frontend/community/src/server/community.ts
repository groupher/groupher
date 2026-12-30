/**
 * Implements Community's server-function boundary for public GraphQL reads.
 *
 *   TanStack route loader
 *     -> typed server function
 *     -> Phoenix GraphQL + public cache headers
 *     -> normalized public DTO for hydration
 *
 * Authenticated community and Post reads use the incoming session and private cache headers. ArticleStats uses the same normalizer as
 * browser and mutation paths before entering the shared Query cache.
 */
import type { ResultOf } from '@graphql-typed-document-node/core'
import { GROUPHER_COMMUNITY_SLUG_HEADER } from '@groupher/contracts/headers'
import { createServerFn } from '@tanstack/react-start'
import { getRequest } from '@tanstack/react-start/server'

import { THREAD } from '~/const/thread'
import { CACHE_TAG } from '~/constant/cache'
import { ARTICLE_ORDER } from '~/constant/gtd'
import { parseDashboard, parseWallpaper } from '~/lib/ssr/parse'
import { normalizeArticleStats } from '~/query/articleStatsNormalize'
import { normalizeCommentPage, type TCommentCollection } from '~/query/commentPage'
import { toArticlePageFilter } from '~/query/filter'
import { projectTicket } from '~/query/ticket'
import { articleStats as articleStatsDocument } from '~/schemas/pages/articleStats'
import { blog as blogDocument } from '~/schemas/pages/blog'
import { changelog, changelogPage } from '~/schemas/pages/changelog'
import { commentPage } from '~/schemas/pages/comment'
import { community as communityDocument } from '~/schemas/pages/community'
import { doc, docPublicNode, docPublicTree, docsCollections } from '~/schemas/pages/doc'
import { post as postDocument, postPage } from '~/schemas/pages/post'
import {
  postTicketProgress as postTicketProgressDocument,
  ticket as ticketDocument,
  ticketKanban,
} from '~/schemas/pages/ticket'
import type {
  TCommunity,
  TDoc,
  TDocPublicTree,
  TPagiGraphQLInput,
  TPagedArticlesParams,
  TPostTicketProgress,
  TPost,
  TDsb,
  TThread,
} from '~/spec'

import { setPublicCacheHeaders, setVolatilePublicCacheHeaders } from './cache-headers'
import { fetchGraphQL, getPrivateRequestToken, setPrivateCacheHeader } from './graphql'
import {
  isCommunityPathContextTrusted,
  isDirectCommunityOriginPage,
  isPlatformHost,
} from './public-path'

export type TCommunityShell = {
  community: TCommunity
  dashboard: TDsb
  wallpaper: ReturnType<typeof parseWallpaper>
}

/** Loads the request-scoped community header used by every public Community server function. */
export const loadCommunityRequestContext = createServerFn({ method: 'GET', strict: false }).handler(
  async () => {
    const request = getRequest()
    setPrivateCacheHeader()
    const slug = request.headers.get(GROUPHER_COMMUNITY_SLUG_HEADER) || ''
    const pathname = new URL(request.url).pathname
    const host = (request.headers.get('x-forwarded-host') || new URL(request.url).host)
      .split(':')[0]
      .toLowerCase()
    return {
      hasSession: Boolean(getPrivateRequestToken()),
      mobilePagination: request.headers.get('sec-ch-ua-mobile') === '?1',
      customDomain: isCommunityPathContextTrusted(pathname, slug) && !isPlatformHost(host),
      directOriginPage: isDirectCommunityOriginPage(host, pathname),
    }
  },
)

/** Reads bootstrap directly from Phoenix, sharing only the transport normalization. */
const readCommunityShell = async (communitySlug: string): Promise<TCommunityShell | null> => {
  const token = getPrivateRequestToken()
  const result = await fetchGraphQL<ResultOf<typeof communityDocument>>(
    communityDocument,
    { slug: communitySlug, userHasLogin: Boolean(token) },
    token,
    { allowErrorCodes: [5504] },
  )
  const community = result.data?.community as unknown as TCommunity | null | undefined
  if (!community) {
    setPrivateCacheHeader()
    return null
  }
  return { community, dashboard: parseDashboard(community), wallpaper: parseWallpaper(community) }
}

const loadCommunity = createServerFn({ method: 'GET', strict: false })
  .validator((data: { community: string }) => data)
  .handler(async ({ data }): Promise<TCommunityShell | null> => {
    setPublicCacheHeaders([CACHE_TAG.communityCache(data.community)])
    return withArticlePageCachePolicy(() => readCommunityShell(data.community))
  })

/** Bypasses browser/CDN GET bootstrap caches after pagination revision mismatch. */
export const refreshCommunity = createServerFn({ method: 'POST', strict: false })
  .validator((data: { community: string }) => data)
  .handler(async ({ data }): Promise<TCommunityShell | null> => {
    setPrivateCacheHeader()
    return readCommunityShell(data.community)
  })

/** Prevents a failed list/recovery shell from entering shared HTTP caches. */
const withArticlePageCachePolicy = async <T>(read: () => Promise<T>): Promise<T> => {
  try {
    return await read()
  } catch (error) {
    setPrivateCacheHeader()
    throw error
  }
}

const setCommunityPageCacheHeaders = (
  community: string,
  tags: readonly string[],
  volatile = false,
): void => {
  const allTags = [CACHE_TAG.communityCache(community), ...tags]
  if (volatile) setVolatilePublicCacheHeaders(allTags)
  else setPublicCacheHeaders(allTags)
}

const loadPosts = createServerFn({ method: 'GET', strict: false })
  .validator(
    (data: { community: string; filter?: TPagedArticlesParams; pagi?: TPagiGraphQLInput }) => data,
  )
  .handler(async ({ data }) =>
    withArticlePageCachePolicy(async () => {
      const filter = toArticlePageFilter(data.filter || { community: data.community })
      setCommunityPageCacheHeaders(
        data.community,
        [CACHE_TAG.articlesCache(data.community, THREAD.POST)],
        filter.order === ARTICLE_ORDER.UPVOTES,
      )
      const token = getPrivateRequestToken()
      const result = await fetchGraphQL<ResultOf<typeof postPage>>(
        postPage,
        {
          filter,
          thread: 'POST',
          pagi: data.pagi,
        },
        token,
      )
      if (!result.data?.postPage) setPrivateCacheHeader()
      return result.data?.postPage ?? null
    }),
  )

const loadPost = createServerFn({ method: 'GET', strict: false })
  .validator((data: { community: string; innerId: string }) => data)
  .handler(async ({ data }) => {
    setCommunityPageCacheHeaders(data.community, [
      CACHE_TAG.articleCache(data.community, THREAD.POST, data.innerId),
      CACHE_TAG.articlesCache(data.community, THREAD.POST),
    ])
    const token = getPrivateRequestToken()
    const result = await withArticlePageCachePolicy(() =>
      fetchGraphQL<ResultOf<typeof postDocument>>(
        postDocument,
        {
          article: { community: data.community, innerId: data.innerId, thread: 'POST' },
        },
        token,
        { allowErrorCodes: [6008] },
      ),
    )
    if (!result.data?.post) setPrivateCacheHeader()
    return (result.data?.post ?? null) as unknown as TPost | null
  })

const loadBlog = createServerFn({ method: 'GET', strict: false })
  .validator((data: { community: string; innerId: string }) => data)
  .handler(async ({ data }) => {
    setCommunityPageCacheHeaders(data.community, [
      CACHE_TAG.articleCache(data.community, THREAD.BLOG, data.innerId),
      CACHE_TAG.articlesCache(data.community, THREAD.BLOG),
    ])
    const result = await fetchGraphQL<ResultOf<typeof blogDocument>>(
      blogDocument,
      {
        article: { community: data.community, innerId: data.innerId, thread: THREAD.BLOG },
      },
      null,
      { allowErrorCodes: [6008] },
    )
    return (result.data?.blog ?? null) as unknown as TPost | null
  })

const loadArticleStats = createServerFn({ method: 'POST', strict: false })
  .validator(
    (data: { community: string; thread: TThread; innerIds: string[]; anonymous?: boolean }) => data,
  )
  .handler(async ({ data }) => {
    const token = getPrivateRequestToken()
    // 只有匿名投影可进入共享 hydration，拒绝跨会话的旧请求。
    if (data.anonymous && token) throw new Error('Article statistics session changed')
    setVolatilePublicCacheHeaders([
      CACHE_TAG.communityCache(data.community),
      CACHE_TAG.articlesCache(data.community, data.thread),
      ...data.innerIds.map((innerId) =>
        CACHE_TAG.articleCache(data.community, data.thread, innerId),
      ),
    ])
    const result = await fetchGraphQL<ResultOf<typeof articleStatsDocument>>(
      articleStatsDocument,
      {
        community: data.community,
        thread: data.thread,
        innerIds: data.innerIds,
      },
      token,
    )
    return (result.data?.articleStats ?? []).map(normalizeArticleStats)
  })

const loadChangelogs = createServerFn({ method: 'GET', strict: false })
  .validator(
    (data: { community: string; filter?: TPagedArticlesParams; pagi?: TPagiGraphQLInput }) => data,
  )
  .handler(async ({ data }) =>
    withArticlePageCachePolicy(async () => {
      const filter = toArticlePageFilter(data.filter || { community: data.community })
      setCommunityPageCacheHeaders(
        data.community,
        [CACHE_TAG.articlesCache(data.community, THREAD.CHANGELOG)],
        filter.order === ARTICLE_ORDER.UPVOTES,
      )
      const result = await fetchGraphQL<ResultOf<typeof changelogPage>>(changelogPage, {
        filter,
        thread: 'CHANGELOG',
        pagi: data.pagi,
      })
      return result.data?.changelogPage ?? null
    }),
  )

const loadChangelog = createServerFn({ method: 'GET', strict: false })
  .validator((data: { community: string; innerId: string }) => data)
  .handler(async ({ data }) => {
    setCommunityPageCacheHeaders(data.community, [
      CACHE_TAG.articleCache(data.community, THREAD.CHANGELOG, data.innerId),
      CACHE_TAG.articlesCache(data.community, THREAD.CHANGELOG),
    ])
    const result = await fetchGraphQL<ResultOf<typeof changelog>>(
      changelog,
      {
        article: { community: data.community, innerId: data.innerId, thread: THREAD.CHANGELOG },
      },
      null,
      { allowErrorCodes: [6008] },
    )
    return (result.data?.changelog ?? null) as unknown as TPost | null
  })

const loadKanban = createServerFn({ method: 'GET', strict: false })
  .validator((data: { community: string; pagi: TPagiGraphQLInput }) => data)
  .handler(async ({ data }) => {
    setPrivateCacheHeader()
    setCommunityPageCacheHeaders(data.community, [CACHE_TAG.ticketListCache(data.community)])
    const result = await fetchGraphQL<ResultOf<typeof ticketKanban>>(ticketKanban, {
      community: data.community,
      pagi: data.pagi,
    })
    return result.data?.ticketKanban ?? null
  })

const loadTicket = createServerFn({ method: 'GET', strict: false })
  .validator((data: { community: string; innerId: number }) => data)
  .handler(async ({ data }) => {
    setPrivateCacheHeader()
    setCommunityPageCacheHeaders(data.community, [
      CACHE_TAG.ticketDetailCache(data.community, data.innerId),
    ])
    const result = await fetchGraphQL<ResultOf<typeof ticketDocument>>(
      ticketDocument,
      {
        community: data.community,
        innerId: data.innerId,
      },
      getPrivateRequestToken(),
      { allowErrorCodes: [6301] },
    )
    return projectTicket(result.data?.ticket ?? null)
  })

const loadPostTicketProgress = createServerFn({ method: 'GET', strict: false })
  .validator((data: { community: string; postInnerIds: number[] }) => data)
  .handler(async ({ data }) => {
    setCommunityPageCacheHeaders(data.community, [
      CACHE_TAG.articlesCache(data.community, THREAD.POST),
    ])
    const token = getPrivateRequestToken()
    const result = await withArticlePageCachePolicy(() =>
      fetchGraphQL<ResultOf<typeof postTicketProgressDocument>>(
        postTicketProgressDocument,
        { community: data.community, postInnerIds: data.postInnerIds },
        token,
      ),
    )
    return (result.data?.postTicketProgress ?? []) as unknown as readonly TPostTicketProgress[]
  })

const loadDocCollections = createServerFn({ method: 'GET', strict: false })
  .validator((data: { community: string }) => data)
  .handler(async ({ data }) => {
    setCommunityPageCacheHeaders(data.community, [CACHE_TAG.docTreeCache(data.community)], true)
    const result = await withArticlePageCachePolicy(() =>
      fetchGraphQL<ResultOf<typeof docsCollections>>(
        docsCollections,
        { community: data.community },
        getPrivateRequestToken(),
        { allowErrorCodes: [5504] },
      ),
    )
    if (!result.data?.docsCollections) setPrivateCacheHeader()
    return result.data?.docsCollections ?? null
  })

const loadDocNode = createServerFn({ method: 'GET', strict: false })
  .validator((data: { community: string; collectionId: string; nodeId: string }) => data)
  .handler(async ({ data }) => {
    setPrivateCacheHeader()
    const result = await fetchGraphQL<ResultOf<typeof docPublicNode>>(
      docPublicNode,
      data,
      getPrivateRequestToken(),
      {
        allowErrorCodes: [5504],
      },
    )
    return result.data?.docPublicNode ?? null
  })

const loadDocTree = createServerFn({ method: 'GET', strict: false })
  .validator((data: { community: string; collectionId: string; anonymous?: boolean }) => data)
  .handler(async ({ data }) => {
    setCommunityPageCacheHeaders(data.community, [CACHE_TAG.docTreeCache(data.community)], true)
    // 共享 Query 只能写入匿名投影，成员直读随当前请求授权。
    const result = await withArticlePageCachePolicy(() =>
      fetchGraphQL<ResultOf<typeof docPublicTree>>(
        docPublicTree,
        { community: data.community, collectionId: data.collectionId },
        data.anonymous ? null : getPrivateRequestToken(),
        { allowErrorCodes: [5504] },
      ),
    )
    if (!result.data?.docPublicTree) setPrivateCacheHeader()
    return (result.data?.docPublicTree ?? null) as unknown as TDocPublicTree | null
  })

const loadDoc = createServerFn({ method: 'GET', strict: false })
  .validator((data: { community: string; innerId: string; anonymous?: boolean }) => data)
  .handler(async ({ data }) => {
    // 镜像正文和绑定可独立于目录版本变化，直达请求必须读取当前公开头。
    setCommunityPageCacheHeaders(
      data.community,
      [CACHE_TAG.articleCache(data.community, THREAD.DOC, data.innerId)],
      true,
    )
    const token = data.anonymous ? null : getPrivateRequestToken()
    const result = await withArticlePageCachePolicy(() =>
      fetchGraphQL<ResultOf<typeof doc>>(
        doc,
        { article: { community: data.community, innerId: data.innerId, thread: THREAD.DOC } },
        token,
        { allowErrorCodes: [6008] },
      ),
    )
    if (!result.data?.doc) setPrivateCacheHeader()
    return (result.data?.doc ?? null) as unknown as TDoc | null
  })

const loadComments = createServerFn({ method: 'POST', strict: false })
  .validator((data: { collection: TCommentCollection; pagi: TPagiGraphQLInput }) => data)
  .handler(async ({ data: { collection, pagi } }) => {
    const { community, thread, innerId } = collection.article
    const token = getPrivateRequestToken()
    setVolatilePublicCacheHeaders([
      CACHE_TAG.communityCache(community),
      CACHE_TAG.commentsListCache(community),
      CACHE_TAG.commentsCache(community, thread, innerId),
    ])
    const result = await fetchGraphQL<ResultOf<typeof commentPage>>(
      commentPage,
      {
        article: collection.article,
        mode: collection.mode,
        filter: { sort: collection.sort || 'ASC_INSERTED' },
        pagi,
      },
      token,
    )
    if (!result.data?.commentPage) throw new Error('Comment page is unavailable')
    return normalizeCommentPage(result.data.commentPage)
  })

export {
  loadBlog,
  loadChangelog,
  loadChangelogs,
  loadArticleStats,
  loadComments,
  loadCommunity,
  loadDoc,
  loadDocCollections,
  loadDocNode,
  loadDocTree,
  loadKanban,
  loadPost,
  loadTicket,
  loadPostTicketProgress,
  loadPosts,
}
