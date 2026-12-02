import { graphql } from '~/graphql/authoring'

export const apiTokenGrantOptions = graphql(`
  query ApiTokenGrantOptions($community: String!) {
    apiTokenGrantOptions(community: $community)
  }
`)

export const pagedApiTokens = graphql(`
  query PagedApiTokens($community: String!, $pagi: OffsetPagiInput!) {
    pagedApiTokens(community: $community, pagi: $pagi) {
      totalCount
      entries {
        id
        userId
        name
        prefix
        permissions
        expiresAt
        revokedAt
      }
    }
  }
`)

export const createApiToken = graphql(`
  mutation CreateApiToken(
    $community: String!
    $name: String!
    $expiresAt: DateTime!
    $permissions: Json!
  ) {
    createApiToken(
      community: $community
      name: $name
      expiresAt: $expiresAt
      permissions: $permissions
    ) {
      token
    }
  }
`)

export const revokeApiToken = graphql(`
  mutation RevokeApiToken($community: String!, $id: ID!) {
    revokeApiToken(community: $community, id: $id) {
      id
      revokedAt
    }
  }
`)
