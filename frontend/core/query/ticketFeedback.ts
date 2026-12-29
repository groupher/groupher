import { queryOptions } from '@tanstack/react-query'

import { browserGraphQLRequest } from '~/graphql/client'
import type {
  FeedbackReason,
  FeedbackSourceInput,
  PagedTicketFeedbackParticipantsQuery,
  PagedTicketFeedbackSourcesQuery,
  PagedTicketFeedbackSourceTicketsQuery,
} from '~/graphql/generated/graphql'
import {
  pagedTicketFeedbackParticipants,
  pagedTicketFeedbackSources,
  pagedTicketFeedbackSourceTickets,
  ticketBoardFeedback,
} from '~/schemas/pages/ticketFeedback'

import { feedbackRefreshMs } from './ticketFeedbackRefresh'

type DirectoryPage = (
  | PagedTicketFeedbackSourcesQuery['ticketFeedbackSources']
  | PagedTicketFeedbackParticipantsQuery['ticketFeedbackParticipants']
  | PagedTicketFeedbackSourceTicketsQuery['ticketFeedbackSourceTickets']
) & {
  scopeParticipation?: PagedTicketFeedbackSourcesQuery['ticketFeedbackSources']['scopeParticipation']
}

export type FeedbackScreen =
  | { type: 'sources' }
  | { type: 'participants'; source: FeedbackSourceInput; reason?: FeedbackReason }
  | { type: 'tickets'; source: FeedbackSourceInput }

/** Reads the current public board, including participants outside the visible Cards page. */
export const feedbackBoardOptions = (community: string) =>
  queryOptions({
    queryKey: ['ticket', 'feedback', community, 'board'],
    queryFn: async ({ signal }) =>
      (await browserGraphQLRequest(ticketBoardFeedback, { community }, { signal }))
        .ticketBoardFeedback,
    enabled: !!community,
    staleTime: 0,
    refetchInterval: ({ state }) =>
      feedbackRefreshMs(state.data?.participation.state === 'PENDING', state.dataUpdateCount),
  })

/** Fetches a single authorized Drawer page, cancelling the request when the screen closes. */
export const feedbackDirectoryOptions = (
  community: string,
  screen: FeedbackScreen,
  accountScope: string | null,
  ticketNumber?: number,
  after?: string,
) =>
  queryOptions({
    queryKey: [
      'ticket',
      'feedback',
      community,
      'directory',
      ticketNumber,
      screen,
      after,
      accountScope,
    ],
    queryFn: async ({ signal }): Promise<DirectoryPage> => {
      const args = { community, ticketNumber, pagi: { cursor: { first: 20, after } } }
      switch (screen.type) {
        case 'sources':
          return (await browserGraphQLRequest(pagedTicketFeedbackSources, args, { signal }))
            .ticketFeedbackSources
        case 'participants':
          return (
            await browserGraphQLRequest(
              pagedTicketFeedbackParticipants,
              { ...args, source: screen.source, reason: screen.reason },
              { signal },
            )
          ).ticketFeedbackParticipants
        case 'tickets':
          return (
            await browserGraphQLRequest(
              pagedTicketFeedbackSourceTickets,
              { community, pagi: args.pagi, source: screen.source },
              { signal },
            )
          ).ticketFeedbackSourceTickets
      }
    },
    staleTime: 0,
    retry: false,
    gcTime: 0,
    refetchInterval: (query) => {
      const page = query.state.data
      const pending =
        page?.state === 'PENDING' ||
        page?.scopeParticipation?.state === 'PENDING' ||
        page?.entries?.some(
          (row) => 'participation' in row && row.participation.state === 'PENDING',
        )
      return feedbackRefreshMs(!!pending, query.state.dataUpdateCount)
    },
  })
