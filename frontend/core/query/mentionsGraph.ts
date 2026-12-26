import { infiniteQueryOptions } from '@tanstack/react-query'

import { graphql } from '~/graphql/authoring'
import { browserGraphQLRequest } from '~/graphql/client'
import type {
  MentionsGraphArticleCommentsQuery,
  MentionsGraphLocatorInput,
  PagedMentionsGraphQuery,
} from '~/lib/graphql/generated/graphql'

import { viewerQueryKeys } from './key'

export const mentionsGraphPage = graphql(`
  "Pages mention relationships around a focused resource in a community."
  query PagedMentionsGraph(
    $community: String!
    $focus: MentionsGraphLocatorInput!
    $after: String
    $first: Int
  ) {
    mentionsGraph(community: $community, focus: $focus, after: $after, first: $first) {
      nodes {
        id
        type
        status
        title
        url
        locator {
          type
          articleInnerId
          commentInnerId
        }
        canOpen
      }
      edges {
        id
        from
        to
        occurrencesCount
      }
      hasNextPage
      endCursor
    }
  }
`)

export const mentionsGraphArticleComments = graphql(`
  "Pages article comments associated with a focused mention graph resource."
  query MentionsGraphArticleComments(
    $community: String!
    $focus: MentionsGraphLocatorInput!
    $after: String
    $first: Int
  ) {
    mentionsGraphArticleComments(
      community: $community
      focus: $focus
      after: $after
      first: $first
    ) {
      comments {
        type
        articleInnerId
        commentInnerId
      }
      hasNextPage
      endCursor
    }
  }
`)

export type MentionsGraphFocus = MentionsGraphLocatorInput

/** Keys the public parent and optional Comment number within the current community. */
export const mentionsGraphLocatorKey = (locator: MentionsGraphFocus): string =>
  `${locator.type}:${locator.articleInnerId}:${locator.commentInnerId ?? ''}`

export const mentionsGraphKeys = {
  all: [...viewerQueryKeys.all, 'mentions-graph'] as const,
  page: (accountScope: string | null, community: string, focus: MentionsGraphFocus) =>
    [...mentionsGraphKeys.all, accountScope, community, 'page', focus] as const,
  articleComments: (accountScope: string | null, community: string, focus: MentionsGraphFocus) =>
    [...mentionsGraphKeys.all, accountScope, community, 'article-comments', focus] as const,
}

const paging = {
  initialPageParam: null as string | null,
  staleTime: 0,
  gcTime: 0,
  refetchOnMount: 'always',
  refetchOnWindowFocus: 'always',
  refetchInterval: 30_000,
  retry: false,
} as const

const nextCursor = (page: { endCursor?: string | null; hasNextPage: boolean }) =>
  page.hasNextPage ? (page.endCursor ?? undefined) : undefined

export const mentionsGraphQueries = {
  page: (accountScope: string | null, community: string, focus: MentionsGraphFocus) =>
    infiniteQueryOptions({
      ...paging,
      getNextPageParam: (page: PagedMentionsGraphQuery['mentionsGraph']) => nextCursor(page),
      queryKey: mentionsGraphKeys.page(accountScope, community, focus),
      queryFn: async ({ pageParam, signal }) =>
        (
          await browserGraphQLRequest(
            mentionsGraphPage,
            {
              community,
              focus,
              after: pageParam,
              first: 20,
            },
            { signal },
          )
        ).mentionsGraph,
    }),
  articleComments: (accountScope: string | null, community: string, focus: MentionsGraphFocus) =>
    infiniteQueryOptions({
      ...paging,
      getNextPageParam: (page: MentionsGraphArticleCommentsQuery['mentionsGraphArticleComments']) =>
        nextCursor(page),
      queryKey: mentionsGraphKeys.articleComments(accountScope, community, focus),
      queryFn: async ({ pageParam, signal }) =>
        (
          await browserGraphQLRequest(
            mentionsGraphArticleComments,
            {
              community,
              focus,
              after: pageParam,
              first: 20,
            },
            { signal },
          )
        ).mentionsGraphArticleComments,
    }),
}
