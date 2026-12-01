import { queryOptions } from '@tanstack/react-query'

import { browserGraphQLRequest } from '~/graphql/client'
import { apiTokenGrantOptions, pagedApiTokens } from '~/schemas/pages/apiToken'

export const apiTokenQueries = {
  list: (community: string, accountScope: string, page: number) =>
    queryOptions({
      queryKey: ['apiToken', community, accountScope, 'list', page],
      queryFn: async () =>
        (
          await browserGraphQLRequest(
            pagedApiTokens,
            {
              community,
              pagi: { offset: { page, size: 20 } },
            },
            { accountScope },
          )
        ).pagedApiTokens,
    }),
  grantOptions: (community: string, accountScope: string) =>
    queryOptions({
      queryKey: ['apiToken', community, accountScope, 'grantOptions'],
      queryFn: async () =>
        (await browserGraphQLRequest(apiTokenGrantOptions, { community }, { accountScope }))
          .apiTokenGrantOptions,
    }),
}

export const apiTokenMutationKeys = {
  create: (community: string, accountScope: string) =>
    ['apiToken', community, accountScope, 'create'] as const,
  revoke: (community: string, accountScope: string) =>
    ['apiToken', community, accountScope, 'revoke'] as const,
}
