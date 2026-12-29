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
    accountScope?: string | null,
  ) =>
    [
      ...ticketQueryKeys.all,
      'kanban',
      visibility,
      community,
      size,
      filter,
      ...(visibility === 'internal' ? [accountScope ?? 'anonymous'] : []),
    ] as const,
  page: (
    community: string,
    status: TTicketStatus,
    pagi: TPagiGraphQLInput,
    visibility: 'public' | 'internal',
    filter: TTicketFilter,
    accountScope?: string | null,
  ) =>
    [
      ...ticketQueryKeys.all,
      'page',
      visibility,
      community,
      status,
      pagi,
      filter,
      ...(visibility === 'internal' ? [accountScope ?? 'anonymous'] : []),
    ] as const,
  internalPage: (
    community: string,
    filter: TTicketFilter,
    pagi: TPagiGraphQLInput,
    accountScope: string | null,
  ) => [...ticketQueryKeys.all, 'internal-page', community, filter, pagi, accountScope] as const,
  detail: (community: string, innerId: string | number, accountScope = 'anonymous') =>
    [...ticketQueryKeys.all, 'detail', community, String(innerId), accountScope] as const,
  internalDetail: (community: string, id: string, accountScope: string | null) =>
    [...ticketQueryKeys.all, 'internal-detail', community, id, accountScope] as const,
  postLinksInternal: (community: string, postId: string, accountScope: string | null) =>
    [...ticketQueryKeys.all, 'post-links-internal', community, postId, accountScope] as const,
  postProgress: (community: string, postInnerIds: readonly number[]) =>
    [
      ...ticketQueryKeys.all,
      'post-progress',
      community,
      [...postInnerIds].sort((a, b) => a - b),
    ] as const,
  searchInternal: (community: string, query: string, type: string, accountScope: string | null) =>
    [
      ...ticketQueryKeys.all,
      'search',
      'internal',
      community,
      type,
      query.trim().toLowerCase(),
      accountScope,
    ] as const,
  assigneeCandidates: (community: string, accountScope: string | null) =>
    [...ticketQueryKeys.all, 'assignee-candidates', community, accountScope] as const,
  tagGroups: (community: string, accountScope: string | null) =>
    [...ticketQueryKeys.all, 'tag-groups', community, accountScope] as const,
}

const kanban = (
  community: string,
  pagi: TPagiGraphQLInput,
  internal = false,
  filter: TTicketFilter = {},
  accountScope?: string | null,
) =>
  queryOptions({
    queryKey: ticketQueryKeys.kanban(
      community,
      internal ? 'internal' : 'public',
      pagi.offset?.size || 20,
      filter,
      accountScope,
    ),
    queryFn: async ({ signal }) => {
      if (internal) {
        const data = await browserGraphQLRequest(
          ticketKanbanInternal,
          { community, pagi, filter },
          { signal, accountScope: accountScope ?? undefined },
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
    enabled: !!community && (!internal || !!accountScope),
    ...(internal ? {} : { meta: { hydration: 'public' as const } }),
  })

const page = (
  community: string,
  status: TTicketStatus,
  pagi: TPagiGraphQLInput,
  internal = false,
  filters: TTicketFilter = {},
  accountScope?: string | null,
) =>
  queryOptions({
    queryKey: ticketQueryKeys.page(
      community,
      status,
      pagi,
      internal ? 'internal' : 'public',
      filters,
      accountScope,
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
          { signal, accountScope: accountScope ?? undefined },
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
    enabled: !!community && (!internal || !!accountScope),
    ...(internal ? {} : { meta: { hydration: 'public' as const } }),
  })

/** 读者详情只保留公开进展，内部活动不进入缓存。 */
export const projectTicket = (
  ticket: import('~/graphql/generated/graphql').TicketQuery['ticket'],
) =>
  ticket
    ? {
        ...ticket,
        activity: null,
        updates: ticket.updates.filter((update) => update.visibility === 'PUBLIC'),
      }
    : null

const detail = (community: string, innerId: string | number, accountScope?: string) =>
  queryOptions({
    queryKey: ticketQueryKeys.detail(community, innerId, accountScope),
    queryFn: async ({ signal }) => {
      const data = await browserGraphQLRequest(
        ticketDocument,
        {
          community,
          innerId: Number(innerId),
        },
        { signal, accountScope },
      )
      return projectTicket(data.ticket)
    },
    staleTime: 0,
    refetchInterval: ({ state }) =>
      feedbackRefreshMs(
        state.data?.feedbackSummary.participation.state === 'PENDING',
        state.dataUpdateCount,
      ),
    enabled: !!community && Number.isInteger(Number(innerId)) && Number(innerId) > 0,
    meta: { hydration: 'private' as const },
  })

const internalDetail = (community: string, id: string, accountScope: string | null) =>
  queryOptions({
    queryKey: ticketQueryKeys.internalDetail(community, id, accountScope),
    queryFn: async ({ signal }) => {
      const data = await browserGraphQLRequest(
        ticketInternal,
        { community, id },
        { signal, accountScope: accountScope ?? undefined },
      )
      return data.ticketInternal
    },
    enabled: !!accountScope && !!community && !!id,
  })

const postLinksInternal = (community: string, postId: string, accountScope: string | null) =>
  queryOptions({
    queryKey: ticketQueryKeys.postLinksInternal(community, postId, accountScope),
    queryFn: async ({ signal }) => {
      const data = await browserGraphQLRequest(
        postTicketLinksInternal,
        { community, postId },
        { signal, accountScope: accountScope ?? undefined },
      )
      return data.postTicketLinksInternal
    },
    enabled: !!accountScope && !!community && !!postId,
  })

const internalPage = (
  community: string,
  filter: TTicketFilter,
  pagi: TPagiGraphQLInput,
  accountScope: string | null,
) =>
  queryOptions({
    queryKey: ticketQueryKeys.internalPage(community, filter, pagi, accountScope),
    queryFn: async ({ signal }) => {
      const data = await browserGraphQLRequest(
        ticketPageInternal,
        { community, filter, pagi },
        { signal, accountScope: accountScope ?? undefined },
      )
      return data.ticketPageInternal
    },
    enabled: !!accountScope && !!community,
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
  type: 'USER' | 'WORKER' | 'CASE',
  accountScope: string | null,
) =>
  queryOptions({
    queryKey: ticketQueryKeys.searchInternal(community, query, type, accountScope),
    queryFn: async ({ signal }) => {
      const data = await browserGraphQLRequest(
        ticketSearch,
        { community, query, type },
        { signal, accountScope: accountScope ?? undefined },
      )
      return data.ticketSearch
    },
    enabled: !!accountScope && !!community && query.trim().length > 0,
  })

const assigneeCandidates = (communityRef: string, accountScope: string | null) =>
  queryOptions({
    queryKey: ticketQueryKeys.assigneeCandidates(communityRef, accountScope),
    queryFn: async ({ signal }) => {
      const data = await browserGraphQLRequest(
        ticketAssigneeCandidates,
        {
          communityRef,
          pagi: toPagiGraphQLInput({ api: 'offset', page: 1, size: 100 }),
        },
        { signal, accountScope: accountScope ?? undefined },
      )
      return (data.pagedCommunityAdminMembers?.entries || []).map(({ user }) => user)
    },
    enabled: !!accountScope && !!communityRef,
    staleTime: 60_000,
  })

const tagGroups = (community: string, accountScope: string | null) =>
  queryOptions({
    queryKey: ticketQueryKeys.tagGroups(community, accountScope),
    queryFn: async ({ signal }) => {
      const data = await browserGraphQLRequest(
        ticketTagGroups,
        { community, thread: 'POST' },
        { signal, accountScope: accountScope ?? undefined },
      )
      return data.communityTagGroups || []
    },
    enabled: !!accountScope && !!community,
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
