import { queryOptions, type QueryClient } from '@tanstack/react-query'

import { graphql } from '~/graphql/authoring'
import { browserGraphQLRequest } from '~/graphql/client'
import type { ReactionMemberPreviewType } from '~/lib/graphql/generated/graphql'
import type { TArticle, TArticleStats, TComment, TEmotion, TEmotionRawType, TUser } from '~/spec'

import { articlePathKey, type TArticlePath } from './articlePath'
import { invalidateExact } from './invalidation/executor'

const memberPreview = graphql(`
  query ReactionMemberPreview(
    $article: ArticlePathInput!
    $commentInnerId: ID
    $type: ReactionMemberPreviewType!
    $emotion: EmotionType
  ) {
    reactionMemberPreview(
      article: $article
      commentInnerId: $commentInnerId
      type: $type
      emotion: $emotion
    ) {
      previewRevision
      previewPending
      latestUsers {
        login
        nickname
        avatar
      }
    }
  }
`)

type TPreview = {
  previewRevision: number
  previewPending: boolean
  latestUsers: TUser[]
}
export type TPreviewRequest = {
  type: ReactionMemberPreviewType
  emotion?: TEmotionRawType
  commandId: string
  commentInnerId?: string
}
export type TMemberPreview = TPreviewRequest & TPreview

const requestsKey = (account: string, path: TArticlePath) =>
  ['reaction-member-preview-requests', account, articlePathKey(path)] as const

const previewKey = (account: string, path: TArticlePath, request: TPreviewRequest) =>
  [
    'reaction-member-preview',
    account,
    articlePathKey(path),
    request.commentInnerId ?? null,
    request.type,
    request.emotion ?? null,
  ] as const

const samePreview = (a: TPreviewRequest, b: TPreviewRequest) =>
  a.type === b.type && a.emotion === b.emotion && a.commentInnerId === b.commentInnerId

/** Records the confirmed key. Only mounted readers start a fresh network request. */
export function requestMemberPreview(
  client: QueryClient,
  account: string | null,
  path: TArticlePath,
  request: TPreviewRequest,
): void {
  if (!account) return
  const filter = { queryKey: previewKey(account, path, request), exact: true }
  void client.cancelQueries(filter)
  void invalidateExact(client, [{ queryKey: filter.queryKey }])
  client.setQueryData<TPreviewRequest[]>(requestsKey(account, path), (previous = []) => [
    ...previous.filter((entry) => !samePreview(entry, request)),
    request,
  ])
}

/** Observes the reaction keys confirmed for this account and public Article path. */
export const memberPreviewRequests = (account: string, path: TArticlePath) =>
  queryOptions<TPreviewRequest[]>({
    queryKey: requestsKey(account, path),
    enabled: false,
    staleTime: Infinity,
  })

/** TanStack cancellation fences earlier responses. Unmounting removes the polling observer. */
export const memberPreviewQuery = (account: string, path: TArticlePath, request: TPreviewRequest) =>
  queryOptions({
    queryKey: previewKey(account, path, request),
    staleTime: Infinity,
    queryFn: async ({ signal }): Promise<TMemberPreview> => {
      const { reactionMemberPreview: preview } = await browserGraphQLRequest(
        memberPreview,
        {
          article: path,
          commentInnerId: request.commentInnerId,
          type: request.type,
          emotion: request.emotion,
        },
        { signal, accountScope: account },
      )
      return { ...request, ...preview, latestUsers: preview.latestUsers }
    },
    refetchOnMount: (query) => (query.state.data?.previewPending ? 'always' : true),
    refetchInterval: (query) =>
      query.state.data?.previewPending && !query.state.error
        ? Math.min(250 * 2 ** Math.min(query.state.dataUpdateCount - 1, 4), 4000)
        : false,
  })

const emotionPreview = (emotions: TEmotion[], preview: TMemberPreview): TEmotion[] =>
  emotions.map((emotion) =>
    emotion.type === preview.emotion && preview.previewRevision >= (emotion.previewRevision ?? 0)
      ? {
          ...emotion,
          latestUsers: preview.latestUsers,
          previewRevision: preview.previewRevision,
          previewPending: preview.previewPending,
        }
      : emotion,
  )

/** Merges confirmed member lists on Article detail and paginated rows by preview revision. */
export function overlayArticlePreviews<T extends TArticle>(
  article: T,
  previews: readonly TMemberPreview[],
  stats?: TArticleStats | null,
): T {
  if (!previews.length) return article
  const meta = { ...article.meta }
  for (const preview of previews) {
    if (preview.type === 'UPVOTE' && preview.previewRevision >= (meta.upvotePreviewRevision ?? 0)) {
      meta.latestUpvotedUsers = preview.latestUsers
      meta.upvotePreviewRevision = preview.previewRevision
      meta.upvotePreviewPending = preview.previewPending
    }
    if (
      preview.type === 'COLLECT' &&
      preview.previewRevision >= (meta.collectPreviewRevision ?? 0)
    ) {
      meta.latestCollectedUsers = preview.latestUsers
      meta.collectPreviewRevision = preview.previewRevision
      meta.collectPreviewPending = preview.previewPending
    }
    if (preview.type === 'EMOTION' && preview.emotion) {
      const emotions = meta.emotions || []
      const count = stats?.emotionCounts.find((item) => item.type === preview.emotion)?.count
      const hasEmotion = emotions.some((item) => item.type === preview.emotion)
      const entries = hasEmotion ? emotions : [...emotions, { type: preview.emotion, count }]
      meta.emotions = emotionPreview(entries, preview)
    }
  }
  return { ...article, meta }
}

/** Merges confirmed avatars on an Article comment or reply while preserving reaction counts. */
export function overlayCommentPreviews(
  comment: TComment,
  previews: readonly TMemberPreview[],
): TComment {
  if (!previews.length) return comment
  let next = comment
  for (const preview of previews) {
    if (
      preview.type === 'UPVOTE' &&
      preview.previewRevision >= (next.meta?.upvotePreviewRevision ?? 0)
    ) {
      next = {
        ...next,
        meta: {
          ...next.meta,
          latestUpvotedUsers: preview.latestUsers,
          upvotePreviewRevision: preview.previewRevision,
          upvotePreviewPending: preview.previewPending,
        },
      }
    }
    if (preview.type === 'EMOTION')
      next = {
        ...next,
        emotions: emotionPreview(next.emotions || [], preview),
      }
  }
  return next
}
