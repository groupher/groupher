import { PRODUCTION_GRAPHQL_ENDPOINT } from './endpoint'

/** Finds a community credential even when intermediaries combined duplicate headers. */
export const hasCommunityBearer = (authorization: string | null): boolean =>
  authorization?.split(',').some((value) => /^[ \t]*[Bb][Ee][Aa][Rr][Ee][Rr] +grp_/.test(value)) ??
  false

/** Returns the product proxy rejection for a community API credential. */
export const rejectProductCommunityBearer = (): Response =>
  Response.json(
    {
      errors: [
        {
          message: `Use ${PRODUCTION_GRAPHQL_ENDPOINT} for community API tokens.`,
          extensions: { code: 'COMMUNITY_TOKEN_REQUIRES_API_HOST' },
        },
      ],
    },
    { status: 403, headers: { 'cache-control': 'no-store' } },
  )
