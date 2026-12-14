import { queryOptions } from '@tanstack/react-query'
import { getOperationAST } from 'graphql'

import { isField } from '~/graphql/ast'
import { browserGraphQLRequest, GraphQLRequestError } from '~/graphql/client'
import { toPagiGraphQLInput } from '~/lib/pagination/params'
import {
  ticket as ticketDocument,
  ticketInternal,
  ticketKanban,
  ticketKanbanInternal,
  ticketPage,
  ticketPageInternal,
  postTicketLinksInternal,
  postTicketProgress,
  ticketSearch,
  ticketAssigneeCandidates,
  ticketTagGroups,
} from '~/schemas/pages/ticket'
import type { TPagiGraphQLInput, TPostTicketProgress, TTicketFilter, TTicketStatus } from '~/spec'

import { feedbackBoardOptions, feedbackDirectoryOptions } from './ticketFeedback'
import { feedbackRefreshMs } from './ticketFeedbackRefresh'

// GraphQL error paths use response names, including aliases in the authored query.
const internalPageRoots = getOperationAST(ticketPageInternal)?.selectionSet.selections.flatMap(
  (field) =>
    isField(field) && field.name.value === 'ticketPageInternal'
      ? [field.alias?.value ?? field.name.value]
      : [],
)

/** Checks whether Passport denied the internal ticket page at its root response path. */
export const isInternalTicketPageDenied = (error: unknown): boolean =>
  error instanceof GraphQLRequestError &&
  error.errors.some(
    ({ extensions, path }) =>
      extensions?.code === 4353 &&
      path?.length === 1 &&
      typeof path[0] === 'string' &&
      internalPageRoots?.includes(path[0]),
  )

export const ticketQueryKeys = {
  all: ['ticket'] as const,
  kanban: (
    community: string,
    visibility: 'public' | 'internal',
    size: number,
    filter: TTicketFilter = {},
  ) => [...ticketQueryKeys.all, 'kanban', visibility, community, size, filter] as const,
  page: (
    community: string,
    status: TTicketStatus,
    pagi: TPagiGraphQLInput,
    visibility: 'public' | 'internal',
    filter: TTicketFilter,
  ) => [...ticketQueryKeys.all, 'page', visibility, community, status, pagi, filter] as const,
  internalPage: (community: string, filter: TTicketFilter, pagi: TPagiGraphQLInput) =>
    [...ticketQueryKeys.all, 'internal-page', community, filter, pagi] as const,
  detail: (community: string, innerId: string | number) =>
    [...ticketQueryKeys.all, 'detail', community, String(innerId)] as const,
  internalDetail: (community: string, id: string) =>
    [...ticketQueryKeys.all, 'internal-detail', community, id] as const,
  postLinksInternal: (community: string, postId: string) =>
    [...ticketQueryKeys.all, 'post-links-internal', community, postId] as const,
  postProgress: (community: string, postInnerIds: readonly number[]) =>
    [
      ...ticketQueryKeys.all,
      'post-progress',
      community,
      [...postInnerIds].sort((a, b) => a - b),
    ] as const,
  searchInternal: (community: string, query: string, type: string) =>
    [
      ...ticketQueryKeys.all,
      'search',
      'internal',
      community,
      type,
      query.trim().toLowerCase(),
    ] as const,
  assigneeCandidates: (community: string) =>
    [...ticketQueryKeys.all, 'assignee-candidates', community] as const,
  tagGroups: (community: string) => [...ticketQueryKeys.all, 'tag-groups', community] as const,
}

const kanban = (
  community: string,
  pagi: TPagiGraphQLInput,
  internal = false,
  filter: TTicketFilter = {},
) =>
  queryOptions({
    queryKey: ticketQueryKeys.kanban(
      community,
      internal ? 'internal' : 'public',
      pagi.offset?.size || 20,
      filter,
    ),
    queryFn: async ({ signal }) => {
      if (internal) {
        const data = await browserGraphQLRequest(
          ticketKanbanInternal,
          { community, pagi, filter },
          { signal },
        )
        return data.ticketKanbanInternal
      }
      const data = await browserGraphQLRequest(ticketKanban, { community, pagi }, { signal })
      return data.ticketKanban
    },
    staleTime: 0,
    refetchInterval: ({ state }) =>
      feedbackRefreshMs(
        [state.data?.todo, state.data?.wip, state.data?.done].some((page) =>
          page?.entries.some((ticket) => ticket.feedbackSummary.participation.state === 'PENDING'),
        ),
        state.dataUpdateCount,
      ),
    enabled: !!community,
    ...(internal ? {} : { meta: { hydration: 'public' as const } }),
  })

const page = (
  community: string,
  status: TTicketStatus,
  pagi: TPagiGraphQLInput,
  internal = false,
  filters: TTicketFilter = {},
) =>
  queryOptions({
    queryKey: ticketQueryKeys.page(
      community,
      status,
      pagi,
      internal ? 'internal' : 'public',
      filters,
    ),
    queryFn: async ({ signal }) => {
      if (internal) {
        const data = await browserGraphQLRequest(
          ticketPageInternal,
          {
            community,
            filter: { ...filters, status },
            pagi,
          },
          { signal },
        )
        return data.ticketPageInternal
      }
      const data = await browserGraphQLRequest(
        ticketPage,
        { community, filter: { status }, pagi },
        { signal },
      )
      return data.ticketPage
    },
    staleTime: 0,
    refetchInterval: ({ state }) =>
      feedbackRefreshMs(
        !!state.data?.entries.some(
          (ticket) => ticket.feedbackSummary.participation.state === 'PENDING',
        ),
        state.dataUpdateCount,
      ),
    enabled: !!community,
    ...(internal ? {} : { meta: { hydration: 'public' as const } }),
  })

const detail = (community: string, innerId: string | number) =>
  queryOptions({
    queryKey: ticketQueryKeys.detail(community, innerId),
    queryFn: async ({ signal }) => {
      const data = await browserGraphQLRequest(
        ticketDocument,
        {
          community,
          innerId: Number(innerId),
        },
        { signal },
      )
      return data.ticket
    },
    staleTime: 0,
    refetchInterval: ({ state }) =>
      feedbackRefreshMs(
        state.data?.feedbackSummary.participation.state === 'PENDING',
        state.dataUpdateCount,
      ),
    enabled: !!community && Number.isInteger(Number(innerId)) && Number(innerId) > 0,
    meta: { hydration: 'public' as const },
  })

const internalDetail = (community: string, id: string) =>
  queryOptions({
    queryKey: ticketQueryKeys.internalDetail(community, id),
    queryFn: async () => {
      const data = await browserGraphQLRequest(ticketInternal, { community, id })
      return data.ticketInternal
    },
    enabled: !!community && !!id,
  })

const postLinksInternal = (community: string, postId: string) =>
  queryOptions({
    queryKey: ticketQueryKeys.postLinksInternal(community, postId),
    queryFn: async () => {
      const data = await browserGraphQLRequest(postTicketLinksInternal, { community, postId })
      return data.postTicketLinksInternal
    },
    enabled: !!community && !!postId,
  })

const internalPage = (community: string, filter: TTicketFilter, pagi: TPagiGraphQLInput) =>
  queryOptions({
    queryKey: ticketQueryKeys.internalPage(community, filter, pagi),
    queryFn: async () => {
      const data = await browserGraphQLRequest(ticketPageInternal, { community, filter, pagi })
      return data.ticketPageInternal
    },
    enabled: !!community,
  })

const postProgress = (community: string, postInnerIds: readonly number[]) => {
  const ids = [...new Set(postInnerIds.filter((id) => Number.isInteger(id) && id > 0))].sort(
    (a, b) => a - b,
  )
  return queryOptions({
    queryKey: ticketQueryKeys.postProgress(community, ids),
    queryFn: async () => {
      const data = await browserGraphQLRequest(postTicketProgress, {
        community,
        postInnerIds: ids,
      })
      return data.postTicketProgress as unknown as readonly TPostTicketProgress[]
    },
    enabled: !!community && ids.length > 0,
    meta: { hydration: 'public' as const },
  })
}

const searchInternal = (
  community: string,
  query: string,
  type: 'USER' | 'WORKER' | 'CASE' = 'USER',
) =>
  queryOptions({
    queryKey: ticketQueryKeys.searchInternal(community, query, type),
    queryFn: async () => {
      const data = await browserGraphQLRequest(ticketSearch, { community, query, type })
      return data.ticketSearch
    },
    enabled: !!community && query.trim().length > 0,
  })

const assigneeCandidates = (communityRef: string) =>
  queryOptions({
    queryKey: ticketQueryKeys.assigneeCandidates(communityRef),
    queryFn: async () => {
      const data = await browserGraphQLRequest(ticketAssigneeCandidates, {
        communityRef,
        pagi: toPagiGraphQLInput({ api: 'offset', page: 1, size: 100 }),
      })
      return (data.pagedCommunityAdminMembers?.entries || []).map(({ user }) => user)
    },
    enabled: !!communityRef,
    staleTime: 60_000,
  })

const tagGroups = (community: string) =>
  queryOptions({
    queryKey: ticketQueryKeys.tagGroups(community),
    queryFn: async () => {
      const data = await browserGraphQLRequest(ticketTagGroups, { community, thread: 'POST' })
      return data.communityTagGroups || []
    },
    enabled: !!community,
    staleTime: 60_000,
  })

export const ticketQueries = {
  boardFeedback: feedbackBoardOptions,
  feedbackDirectory: feedbackDirectoryOptions,
  kanban,
  page,
  detail,
  internalDetail,
  postLinksInternal,
  internalPage,
  postProgress,
  searchInternal,
  assigneeCandidates,
  tagGroups,
}
