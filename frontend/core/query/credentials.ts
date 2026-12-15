import { queryOptions } from '@tanstack/react-query'

import { browserGraphQLRequest } from '~/graphql/client'
import {
  credentialCommunities,
  credentialGrantOptions,
  pagedCredentials,
} from '~/schemas/pages/credentials'

/** Matches all credential list pages for this account and credential mode. */
export const credentialListPrefix = (mode: 'API' | 'MCP', accountScope: string) =>
  ['credential', mode, accountScope, 'list'] as const

export const credentialQueries = {
  communities: (accountScope: string) =>
    queryOptions({
      queryKey: ['credential', accountScope, 'communities'],
      queryFn: async () =>
        (await browserGraphQLRequest(credentialCommunities, {}, { accountScope }))
          .credentialCommunities,
    }),
  grantOptions: (mode: 'API' | 'MCP', community: string, accountScope: string) =>
    queryOptions({
      queryKey: ['credential', mode, community, accountScope, 'grantOptions'],
      queryFn: async () =>
        (await browserGraphQLRequest(credentialGrantOptions, { mode, community }, { accountScope }))
          .credentialGrantOptions,
    }),
  list: (mode: 'API' | 'MCP', accountScope: string, page: number) =>
    queryOptions({
      queryKey: [...credentialListPrefix(mode, accountScope), page],
      queryFn: async () =>
        (
          await browserGraphQLRequest(
            pagedCredentials,
            {
              mode,
              pagi: { page, size: 20 },
            },
            { accountScope },
          )
        ).pagedCredentials,
    }),
}

export const credentialMutationKeys = {
  create: (mode: 'API' | 'MCP', community: string, accountScope: string) =>
    ['credential', mode, community, accountScope, 'create'] as const,
  revoke: (mode: 'API' | 'MCP', community: string, accountScope: string) =>
    ['credential', mode, community, accountScope, 'revoke'] as const,
  rotate: (mode: 'API' | 'MCP', community: string, accountScope: string) =>
    ['credential', mode, community, accountScope, 'rotate'] as const,
  addGrant: (mode: 'API' | 'MCP', community: string, accountScope: string) =>
    ['credential', mode, community, accountScope, 'addGrant'] as const,
  updateGrant: (mode: 'API' | 'MCP', community: string, accountScope: string) =>
    ['credential', mode, community, accountScope, 'updateGrant'] as const,
  revokeGrant: (mode: 'API' | 'MCP', community: string, accountScope: string) =>
    ['credential', mode, community, accountScope, 'revokeGrant'] as const,
}
