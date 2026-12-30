import { graphql } from '~/graphql/authoring'

const docCover = graphql(`
  query DocCover($community: String!, $collectionId: ID!, $view: DocCoverView = PUBLIC) {
    docCover(community: $community, collectionId: $collectionId, view: $view) {
      cards {
        id
        groupNodeId
        index
        appearance
        title
        items {
          ...DocCoverItemFields
        }
      }
      pinnedDocs {
        nodeId
        index
        appearance
        href
        doc {
          title
          author {
            avatar
            nickname
          }
          thumbnail
        }
      }
    }
  }
`)

const schema = {
  docCover,
}

export default schema
