import { queryOptions } from '@tanstack/react-query'

import { browserGraphQLRequest } from '~/graphql/client'
import {
  communitySubscriptionChoice,
  pagedCommunitySubscribers,
  pagedOwnCommunitySubscriptions,
} from '~/schemas/pages/community'

const prefix = (accountScope: string) =>
  ['viewer', accountScope, 'community-subscriptions'] as const
const choiceKey = (accountScope: string, community: string) =>
  [...prefix(accountScope), 'choice', community] as const

export const communitySubscriptionKeys = { prefix, choice: choiceKey }

const choice = (accountScope: string, community: string) =>
  queryOptions({
    queryKey: choiceKey(accountScope, community),
    enabled: !!accountScope && !!community,
    queryFn: async ({ signal }) =>
      (
        await browserGraphQLRequest(
          communitySubscriptionChoice,
          { community },
          { signal, accountScope },
        )
      ).communitySubscriptionChoice,
  })

const page = (accountScope: string, community: string | null, page: number) =>
  queryOptions({
    queryKey: [...prefix(accountScope), 'page', community, page] as const,
    queryFn: async ({ signal }) => {
      const pagi = { offset: { page, size: 20 } }
      const options = { signal, accountScope }
      if (community) {
        const result = await browserGraphQLRequest(
          pagedCommunitySubscribers,
          { community, pagi },
          options,
        )
        return result.pagedCommunitySubscribers
      }
      const result = await browserGraphQLRequest(pagedOwnCommunitySubscriptions, { pagi }, options)
      return result.pagedOwnCommunitySubscriptions
    },
  })

export const communitySubscriptionQueries = { choice, page }
