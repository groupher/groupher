import { graphql } from '~/graphql/authoring'

export const credentialGrantOptions = graphql(`
  query CredentialGrantOptions($mode: CredentialMode!, $community: String!) {
    credentialGrantOptions(mode: $mode, community: $community) {
      action
      requires
    }
  }
`)

export const pagedCredentials = graphql(`
  query PagedCredentials($mode: CredentialMode!, $community: String, $pagi: OffsetPagiInput!) {
    pagedCredentials(mode: $mode, community: $community, pagi: $pagi) {
      totalCount
      entries {
        id
        isOwner
        mode
        name
        type
        prefix
        issuedAt
        issuer {
          login
        }
        grants {
          id
          community {
            slug
            title
            logo
          }
          permissions
          canRevoke
          canUpdate
        }
        expiresAt
        revokedAt
        status
        lastUsedAt
        canRevokeCredential
        canRotate
        canUpdate
        unmanagedGrantCount
      }
    }
  }
`)

export const createCredential = graphql(`
  mutation CreateCredential(
    $mode: CredentialMode!
    $name: String!
    $expiresAt: DateTime!
    $grants: [CredentialGrantInput!]!
  ) {
    createCredential(mode: $mode, name: $name, expiresAt: $expiresAt, grants: $grants) {
      token
      credential {
        id
      }
    }
  }
`)

export const revokeCredential = graphql(`
  mutation RevokeCredential($id: ID!) {
    revokeCredential(id: $id) {
      id
      revokedAt
    }
  }
`)

export const rotateCredential = graphql(`
  mutation RotateCredential($id: ID!) {
    rotateCredential(id: $id) {
      token
      credential {
        id
      }
    }
  }
`)

export const revokeCredentialGrant = graphql(`
  mutation RevokeCredentialGrant($id: ID!, $community: String!) {
    revokeCredentialGrant(id: $id, community: $community) {
      id
    }
  }
`)

export const updateCredentialGrant = graphql(`
  mutation UpdateCredentialGrant($id: ID!, $community: String!, $permissions: Json!) {
    updateCredentialGrant(id: $id, community: $community, permissions: $permissions) {
      id
    }
  }
`)

export const credentialCommunities = graphql(`
  query CredentialCommunities {
    credentialCommunities {
      slug
      title
    }
  }
`)

export const addCredentialGrant = graphql(`
  mutation AddCredentialGrant($id: ID!, $community: String!, $permissions: Json!) {
    addCredentialGrant(id: $id, community: $community, permissions: $permissions) {
      id
    }
  }
`)
