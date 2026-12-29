import { graphql } from '~/graphql/authoring'

export const searchOwnedArticles = graphql(`
  query SearchOwnedArticles(
    $communityRef: String!
    $text: String!
    $thread: ArticleThread!
    $pagi: PagiInput
  ) {
    searchOwnedArticles(communityRef: $communityRef, text: $text, thread: $thread, pagi: $pagi) {
      entries {
        id
        path {
          community
          thread
          innerId
        }
        title
        digest
        upvotesCount
        commentsCount
      }
      endCursor
      hasNextPage
    }
  }
`)
