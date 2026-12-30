import { graphql } from '~/graphql/authoring'

export const doc = graphql(`
  query Doc($article: ArticlePathInput!) {
    doc(article: $article) {
      id
      ...DocFields
      subtitle
      ...DocDetailFields
    }
  }
`)

export const docsCollections = graphql(`
  query DocsCollections($community: String!) {
    docsCollections(community: $community) {
      defaultCollectionId
      collections {
        id
        slug
        title
      }
    }
  }
`)

export const docPublicNode = graphql(`
  query DocPublicNode($community: String!, $collectionId: ID!, $nodeId: ID!) {
    docPublicNode(community: $community, collectionId: $collectionId, nodeId: $nodeId) {
      id
      type
      docId
      href
      unlisted
    }
  }
`)

export const docPublicTree = graphql(`
  query DocPublicTree($community: String!, $collectionId: ID!) {
    docPublicTree(community: $community, collectionId: $collectionId) {
      tabs {
        ...DocPublicTreeNodeFields
        pins {
          ...DocPublicTreeNodeFields
        }
        groups {
          ...DocPublicTreeGroupFields
        }
      }
    }
  }
`)

export const docPage = graphql(`
  query PagedDocs($pagi: PagiInput, $filter: ArticlePageFilter) {
    docPage(pagi: $pagi, filter: $filter) {
      pinnedEntries {
        ...DocLiteFields
      }
      entries {
        ...DocLiteFields
      }
      pageInfo {
        __typename
        hasNextPage
        hasPreviousPage
        ... on OffsetPageInfo {
          page
          size
          totalCount
          totalPages
        }
        ... on CursorPageInfo {
          startCursor
          endCursor
        }
      }
    }
  }
`)
