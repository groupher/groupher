/**
 * Constructs stable TanStack Query identities for shared Groupher server state.
 *
 *   normalized domain input
 *     -> domain-specific key constructor
 *     -> Query cache / invalidation / hydration lookup
 *
 * This module only constructs keys and canonicalizes key inputs. Cache matching and mutation
 * behavior remain in their owning cache or invalidation modules.
 */
import { DEFAULT_EFFECTIVE_PAGI_CONFIG, pagiConfigKey } from '~/lib/pagination/params'
import type { TPagedArticlesParams, TPagiRequest, TEffectivePagiConfig, TThread } from '~/spec'

export type TNormalizedArticleFilter = {
  community: string
  page: number
  size: number
  communityTag: string | null
  communityTags: string[]
  cat: string | null
  order: string | null
  when: string | null
  sort: string | null
}

export type TNormalizedArticlePageFilter = Omit<TNormalizedArticleFilter, 'page' | 'size'>

const normalizeText = (value: string | null | undefined): string | null => {
  const normalized = value?.trim()
  return normalized ? normalized : null
}

const normalizeTextList = (values: string[] | null | undefined): string[] =>
  [...new Set((values || []).map((value) => value.trim()).filter(Boolean))].sort()

/** Canonicalizes supported list filters so keys and query variables stay aligned. */
export const normalizeArticleFilter = (filter: TPagedArticlesParams): TNormalizedArticleFilter => ({
  community: (filter.community || '').trim(),
  page: filter.page && filter.page > 0 ? filter.page : 1,
  size: filter.size && filter.size > 0 ? filter.size : 20,
  communityTag: normalizeText(filter.communityTag),
  communityTags: normalizeTextList(filter.communityTags),
  cat: normalizeText(filter.cat),
  order: normalizeText(filter.order),
  when: normalizeText(filter.when),
  sort: normalizeText(filter.sort),
})

/** Removes transport paging from the domain filter used by the new page contract. */
export const normalizeArticlePageFilter = (
  filter: TPagedArticlesParams,
): TNormalizedArticlePageFilter => {
  const { page: _page, size: _size, ...domainFilter } = normalizeArticleFilter(filter)
  return domainFilter
}

const pagiRequestKey = (
  request: TPagiRequest | undefined,
  config: TEffectivePagiConfig,
  filter: TPagedArticlesParams,
) => {
  const normalized = normalizeArticleFilter(filter)
  const api = request?.api || config.api
  if (api === 'cursor') {
    return {
      first: request?.api === 'cursor' ? request.first : (filter.size ?? config.defaultSize),
      ...(filter.after ? { initialAfter: filter.after } : {}),
    }
  }

  return {
    page: request?.api === 'offset' ? request.page : normalized.page,
    size: request?.api === 'offset' ? request.size : (filter.size ?? config.defaultSize),
  }
}

/** True only for the one changelog result that the community-scoped SSR cache can represent. */
export const isCanonicalDefaultArticleFilter = (filter: TPagedArticlesParams): boolean => {
  const normalized = normalizeArticleFilter(filter)

  return (
    !!normalized.community &&
    !filter.after &&
    normalized.page === 1 &&
    normalized.size === 20 &&
    normalized.communityTag === null &&
    normalized.communityTags.length === 0 &&
    normalized.cat === null &&
    normalized.order === null &&
    normalized.when === null &&
    normalized.sort === null
  )
}

/** Constructors for public Article content, stats, tag, and list query identities. */
export const articleQueryKeys = {
  all: ['article'] as const,
  pagiPosts: (
    filter: TPagedArticlesParams,
    config: TEffectivePagiConfig = DEFAULT_EFFECTIVE_PAGI_CONFIG,
    request?: TPagiRequest,
  ) =>
    [
      ...articleQueryKeys.all,
      'posts',
      'pagi',
      pagiConfigKey(config),
      normalizeArticlePageFilter(filter),
      pagiRequestKey(request, config, filter),
    ] as const,
  pagiChangelogs: (
    filter: TPagedArticlesParams,
    config: TEffectivePagiConfig = DEFAULT_EFFECTIVE_PAGI_CONFIG,
    request?: TPagiRequest,
  ) =>
    [
      ...articleQueryKeys.all,
      'changelogs',
      'pagi',
      pagiConfigKey(config),
      normalizeArticlePageFilter(filter),
      pagiRequestKey(request, config, filter),
    ] as const,
  detail: (community: string, thread: TThread, innerId: string | number) =>
    [...articleQueryKeys.all, 'detail', community, thread, String(innerId)] as const,
  statsPrefix: (community: string, thread: TThread) =>
    [...articleQueryKeys.all, 'article-stats', community, thread] as const,
  stats: (community: string, thread: TThread, innerId: string | number) =>
    [...articleQueryKeys.statsPrefix(community, thread), String(innerId)] as const,
  statsBatch: (community: string, thread: TThread, innerIds: readonly (string | number)[]) =>
    [...articleQueryKeys.statsPrefix(community, thread), [...innerIds].map(String).sort()] as const,
  tagStats: (community: string, thread: TThread, slug: string | null | undefined) =>
    [...articleQueryKeys.all, 'tag-stats', community, thread, normalizeText(slug)] as const,
  tagGroups: (community: string, thread: TThread) =>
    [...articleQueryKeys.all, 'tag-groups', community, thread] as const,
}

/** Constructors for Comment list and reconcile query identities. */
export const commentKeys = {
  all: ['comment'] as const,
  articlePrefix: (community: string, thread: TThread, innerId: string | number) =>
    [...commentKeys.all, 'list', community, thread, String(innerId)] as const,
  list: (
    community: string,
    thread: TThread,
    innerId: string | number,
    page = 1,
    mode = 'REPLIES',
  ) => [...commentKeys.all, 'list', community, thread, String(innerId), { mode, page }] as const,
  page: (
    community: string,
    thread: TThread,
    innerId: string | number,
    collection: object,
    config: object,
    position: object,
  ) =>
    [
      ...commentKeys.articlePrefix(community, thread, innerId),
      'page',
      collection,
      config,
      position,
    ] as const,
  reconcile: (
    community: string,
    thread: TThread,
    innerId: string | number,
    commentRefs: readonly string[],
    accountScope: string,
  ) =>
    [
      ...commentKeys.articlePrefix(community, thread, innerId),
      'reconcile',
      accountScope,
      [...commentRefs].sort(),
    ] as const,
  matchesArticle: (
    query: { queryKey: readonly unknown[] },
    community: string,
    thread: TThread,
    innerId: string | number,
  ): boolean => {
    const prefix = commentKeys.articlePrefix(community, thread, innerId)
    return prefix.every((part, index) => query.queryKey[index] === part)
  },
}

/** Constructors for account-scoped Article and Comment private-state query identities. */
export const viewerQueryKeys = {
  all: ['viewer'] as const,
  session: () => [...viewerQueryKeys.all, 'session'] as const,
  pageAnnotations: (accountScope: string, community: string, innerId: string) =>
    [...viewerQueryKeys.all, accountScope, 'page-annotations', community, innerId] as const,
  globalPassport: (accountScope: string) =>
    [...viewerQueryKeys.all, accountScope, 'global-passport'] as const,
  communityAdmin: (accountScope: string, communitySlug: string) =>
    [...viewerQueryKeys.all, accountScope, 'community-admin', communitySlug] as const,
  communityGateFacts: (accountScope: string, communitySlug: string) =>
    [...viewerQueryKeys.all, accountScope, 'community-gate-facts', communitySlug] as const,
  articleWorkingCopiesPrefix: (accountScope: string, articleId: string) =>
    [...viewerQueryKeys.all, accountScope, 'article-working-copies', articleId] as const,
  articleWorkingCopies: (accountScope: string, articleId: string, community: string) =>
    [...viewerQueryKeys.articleWorkingCopiesPrefix(accountScope, articleId), community] as const,
  articleStatePrefix: (accountScope: string) =>
    [...viewerQueryKeys.all, accountScope, 'article-state'] as const,
  articleStates: (accountScope: string, articlePathKeys: readonly string[]) =>
    [...viewerQueryKeys.articleStatePrefix(accountScope), [...articlePathKeys].sort()] as const,
  articleInteractionStatePrefix: (accountScope: string) =>
    [...viewerQueryKeys.all, accountScope, 'article-interaction-state'] as const,
  articleInteractionStates: (accountScope: string, articlePathKeys: readonly string[]) =>
    [
      ...viewerQueryKeys.articleInteractionStatePrefix(accountScope),
      [...articlePathKeys].sort(),
    ] as const,
  commentStatePrefix: (accountScope: string, articleKey: string) =>
    [...viewerQueryKeys.all, accountScope, 'comment-state', articleKey] as const,
  commentStates: (accountScope: string, articleKey: string, commentInnerIds: readonly string[]) =>
    [
      ...viewerQueryKeys.commentStatePrefix(accountScope, articleKey),
      [...commentInnerIds].sort(),
    ] as const,
  commentSummary: (accountScope: string, articleKey: string) =>
    [...viewerQueryKeys.all, accountScope || 'anonymous', 'comment-summary', articleKey] as const,
  myReportsPrefix: (accountScope: string) =>
    [...viewerQueryKeys.all, accountScope || 'anonymous', 'my-reports'] as const,
  myReports: (accountScope: string, page: number) =>
    [...viewerQueryKeys.myReportsPrefix(accountScope), page] as const,
  reviewQueue: (accountScope: string, community: string, page: number) =>
    [...viewerQueryKeys.all, accountScope, 'cms-content-review', community, page] as const,
  reviewHistory: (accountScope: string, target: unknown, page: number) =>
    [...viewerQueryKeys.all, accountScope, 'content-review-history', target, page] as const,
  reviewBotConfig: (accountScope: string, community: string, subjectType: string) =>
    [...viewerQueryKeys.all, accountScope, 'review-bot-config', community, subjectType] as const,
  alertWall: (accountScope: string, community: string, page: number, history = false) =>
    [
      ...viewerQueryKeys.all,
      accountScope,
      history ? 'alert-wall-history' : 'alert-wall',
      community,
      page,
    ] as const,
  alertItemReports: (accountScope: string, itemId: string, page: number) =>
    [...viewerQueryKeys.all, accountScope, 'alert-wall-item-reports', itemId, page] as const,
  artimentReview: (accountScope: string, target: unknown) =>
    [...viewerQueryKeys.all, accountScope || 'anonymous', 'content-review', target] as const,
}

/** Constructors for serialized optimistic mutation lanes. */
export const mutationKeys = {
  all: ['mutation'] as const,
  article: (articleKey: string, operation: string) =>
    [...mutationKeys.all, 'article', articleKey, operation] as const,
  comment: (commentKey: string, operation: string) =>
    [...mutationKeys.all, 'comment', commentKey, operation] as const,
}

/** Constructors for visitor-analysis query identities. */
export const visitorKeys = {
  all: ['visitor-location-map'] as const,
  locationMap: (community: string, locale: string) =>
    [...visitorKeys.all, community, locale] as const,
}
