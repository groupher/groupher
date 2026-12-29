import { graphql } from '~/graphql/authoring'

export const post = graphql(`
  "Get post by id"
  query Post($article: ArticlePathInput!) {
    post(article: $article) {
      id
      ...PostFields
      ...PostDetailFields
    }
  }
`)

export const pagedPublishedPosts = graphql(`
  "Paged published posts"
  query PagedPublishedPosts($login: String!, $filter: ArticlePageFilter, $pagi: PagiInput) {
    pagedPublishedPosts(login: $login, filter: $filter, pagi: $pagi) {
      pinnedEntries {
        ...PostLiteFields
      }
      entries {
        ...PostLiteFields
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

export const postPage = graphql(`
  "Article Lite page using the shared offset/cursor pagination contract"
  query PagedPosts($pagi: PagiInput, $filter: PostFilter, $thread: PostThread = POST) {
    postPage(pagi: $pagi, filter: $filter, thread: $thread) {
      pinnedEntries {
        ...PostLiteFields
      }
      entries {
        ...PostLiteFields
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

export const postPageAnnotations = graphql(`
  "Reads annotations visible to the current reader across a post and its replies"
  query PostPageAnnotations($article: ArticlePathInput!, $community: String!) {
    post(article: $article) {
      widgetModerationItems(community: $community) {
        submissionId
        itemType
        itemKey
        label
        removed
      }
      recoverableWidgetReplies(community: $community)
      submissionAttachments(community: $community) {
        filename
        commentInnerId
        downloadUrl
      }
      pageAnnotations(community: $community) {
        id
        publicAuthor {
          nickname
          type
          number
          opaqueAuthorKey
        }
        commentInnerId
        imageUrl
        hostUrl
        thumbnailUrl
        note
      }
    }
  }
`)

export const moderateWidgetItem = graphql(`
  mutation ModerateWidgetItem(
    $article: ArticlePathInput!
    $submissionId: ID!
    $itemType: WidgetItemType!
    $itemKey: ID!
    $removed: Boolean!
    $commandId: ID!
  ) {
    moderateWidgetItem(
      article: $article
      submissionId: $submissionId
      itemType: $itemType
      itemKey: $itemKey
      removed: $removed
      commandId: $commandId
    )
  }
`)

export const restoreWidgetReply = graphql(`
  mutation RestoreWidgetReply($comment: CommentPathInput!, $commandId: ID!) {
    restoreComment(comment: $comment, commandId: $commandId) {
      commandId
    }
  }
`)

export const widgetAnnotationSummary = graphql(`
  "Reads a visible annotation excerpt from the main Post for the Widget source label"
  query WidgetAnnotationSummary($article: ArticlePathInput!, $community: String!) {
    post(article: $article) {
      widgetSiteName
      widgetEnvironment(community: $community) {
        browser
        os
        width
        height
        appVersion
      }
      widgetAnnotationSummary(community: $community)
    }
  }
`)

export const widgetCommentSource = graphql(`
  "Reads the selected Widget reply's source details for the current reader"
  query WidgetCommentSource($comment: CommentPathInput!, $community: String!) {
    oneComment(comment: $comment) {
      widgetSite
      widgetSiteName
      widgetEnvironment(community: $community) {
        browser
        os
        width
        height
        appVersion
      }
    }
  }
`)
