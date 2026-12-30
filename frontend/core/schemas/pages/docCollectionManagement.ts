import { graphql } from '~/graphql/authoring'

export const createDocsCollection = graphql(`
  mutation CreateDocsCollection(
    $community: String!
    $slug: String!
    $title: String!
    $commandId: ID!
  ) {
    createDocsCollection(community: $community, slug: $slug, title: $title, commandId: $commandId) {
      id
      title
      slug
    }
  }
`)

export const setDefaultDocsCollection = graphql(`
  mutation SetDefaultDocsCollection($community: String!, $collectionId: ID!, $commandId: ID!) {
    setDefaultDocsCollection(
      community: $community
      collectionId: $collectionId
      commandId: $commandId
    ) {
      id
      title
      slug
    }
  }
`)
