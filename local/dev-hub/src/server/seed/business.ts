import {
  createApiSdk,
  type ApiSdk,
  type GraphQLTransport,
  type PublisherCommand,
} from '@groupher/api-sdk'

import { publish, publisherEndpoint } from './publisher.ts'

type SeedBusinessOptions = {
  phoenix: URL
  publicRoot: string
  viewerFetch?: typeof fetch
  publishCommand?: typeof publish
}

/** GraphQL-only client for fixture session and working-copy reads. */
export function createSeedGraphqlSdk(phoenix: URL, viewerFetch: typeof fetch = fetch): ApiSdk {
  return createApiSdk({
    endpoint: phoenix,
    graphqlTransport: ((url, init) => viewerFetch(url, init)) as GraphQLTransport,
  })
}

/**
 * Shared business client for the seed fixture. The host keeps the Portless/CI transport and
 * the fixture ledger; the SDK owns the formal documents, credentials and command envelopes.
 */
export function createSeedBusinessSdk(options: SeedBusinessOptions): ApiSdk {
  const publishCommand = options.publishCommand ?? publish
  return createApiSdk({
    endpoint: options.phoenix,
    publisherEndpoint: publisherEndpoint(options.publicRoot),
    graphqlTransport: ((url, init) =>
      (options.viewerFetch ?? fetch)(url, init)) as GraphQLTransport,
    publisherTransport: async (_url, init) => {
      const authorization = new Headers(init?.headers).get('authorization')
      const token = authorization?.startsWith('Bearer ')
        ? authorization.slice('Bearer '.length)
        : ''
      if (!token) throw new Error('Missing local Publisher credential.')
      const command = JSON.parse(String(init?.body)) as PublisherCommand
      return publishCommand(options.publicRoot, token, command)
    },
  })
}
