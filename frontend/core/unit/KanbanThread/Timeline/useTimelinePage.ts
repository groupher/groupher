import { useInfiniteQuery } from '@tanstack/react-query'

import { browserGraphQLRequest } from '~/graphql/client'
import { feedbackRefreshMs } from '~/query/ticketFeedbackRefresh'
import { ticketTimelinePage } from '~/schemas/pages/ticket'
import type { TTicketFilter } from '~/spec'
import useAccount from '~/stores/account/hooks'

import { DAY, DAYS } from './geometry'

/** Pages scheduled and unscheduled rows independently of Cards column pagination. */
export default function useTimelinePage(
  community: string,
  start: number,
  unscheduled: boolean,
  filter: TTicketFilter,
) {
  const { accountScope } = useAccount()
  return useInfiniteQuery({
    queryKey: [
      'ticket',
      'timeline',
      community,
      unscheduled ? 'unscheduled' : start,
      filter,
      accountScope,
    ],
    initialPageParam: 1,
    queryFn: async ({ pageParam, signal }) => {
      const result = await browserGraphQLRequest(
        ticketTimelinePage,
        {
          community,
          windowStart: new Date(start).toISOString(),
          windowEnd: new Date(start + DAYS * DAY).toISOString(),
          unscheduled,
          filter,
          pagi: { offset: { page: pageParam, size: 100 } },
        },
        { signal, accountScope: accountScope ?? undefined },
      )
      return result.ticketTimeline
    },
    getNextPageParam: (last, pages) => (last.hasNextPage ? pages.length + 1 : undefined),
    enabled: Boolean(community && accountScope),
    staleTime: 0,
    refetchInterval: feedbackRefreshMs(false, 0),
  })
}
