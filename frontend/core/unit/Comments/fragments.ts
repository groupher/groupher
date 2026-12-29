import { graphql } from '~/graphql/authoring'

export const CommentAuthorFields = graphql(`
  fragment CommentAuthorFields on User {
    login
    nickname
    avatar
    bio
    shortbio
  }
`)

export const CommentEmotionFields = graphql(`
  fragment CommentEmotionFields on EmotionStat {
    type
    count
    viewerHasReacted
    previewRevision
    previewPending
    latestUsers {
      login
      nickname
      avatar
    }
  }
`)

export const CommentMetaFields = graphql(`
  fragment CommentMetaFields on CommentMeta {
    upvotePreviewRevision
    upvotePreviewPending
    latestUpvotedUsers {
      login
      nickname
      avatar
    }
    isArticleAuthorUpvoted
    isReplyToOthers
  }
`)

export const CommentFields = graphql(`
  fragment CommentFields on Comment {
    innerId
    rootInnerId
    body {
      html
      json
    }
    bodyVersion
    source
    publicAuthor {
      type
      nickname
      avatar
    }
    author {
      ...CommentAuthorFields
    }
    meta {
      ...CommentMetaFields
    }
    emotions {
      ...CommentEmotionFields
    }
    isPinned
    isSolution
    floor
    upvotesCount
    commentInteractionRevision
    upvoteRevision
    emotionStatsRevision
    isArticleAuthor
    viewerHasUpvoted
    repliesCount
    repliesRevision
    hasReplyEntries
    isFolded
    lastReplyAt
    replyParticipants {
      ref
      login
      nickname
      avatar
    }
    insertedAt
    updatedAt
  }
`)

// Public comment queries intentionally omit every viewer-owned field. The
// browser loads those fields through Q.viewer.commentStates after hydration.
export const CommentPublicEmotionFields = graphql(`
  fragment CommentPublicEmotionFields on EmotionStat {
    type
    count
    previewRevision
    previewPending
    latestUsers {
      login
      nickname
      avatar
    }
  }
`)

export const CommentPublicAuthorFields = graphql(`
  fragment CommentPublicAuthorFields on User {
    login
    nickname
    avatar
    bio
  }
`)

export const CommentPublicFields = graphql(`
  fragment CommentPublicFields on Comment {
    ...CommentReferenceFields
    isPinned
    isSolution
    upvotesCount
    commentInteractionRevision
    upvoteRevision
    emotionStatsRevision
    repliesCount
    repliesRevision
    hasReplyEntries
    lastReplyAt
  }
`)

export const CommentReferenceFields = graphql(`
  fragment CommentReferenceFields on Comment {
    innerId
    rootInnerId
    body {
      html
      json
    }
    bodyVersion
    source
    publicAuthor {
      type
      nickname
      avatar
    }
    author {
      ...CommentPublicAuthorFields
    }
    meta {
      ...CommentMetaFields
    }
    emotions {
      ...CommentPublicEmotionFields
    }
    floor
    isArticleAuthor
    isFolded
    replyParticipants {
      ref
      login
      nickname
      avatar
    }
    insertedAt
  }
`)

export const CommentPublicReplyFields = graphql(`
  fragment CommentPublicReplyFields on CommentReply {
    innerId
    rootInnerId
    body {
      html
      json
    }
    bodyVersion
    source
    publicAuthor {
      type
      nickname
      avatar
    }
    author {
      ...CommentPublicAuthorFields
    }
    meta {
      ...CommentMetaFields
    }
    emotions {
      ...CommentPublicEmotionFields
    }
    isPinned
    isSolution
    floor
    upvotesCount
    commentInteractionRevision
    upvoteRevision
    emotionStatsRevision
    isArticleAuthor
    repliesCount
    repliesRevision
    hasReplyEntries
    isFolded
    lastReplyAt
    replyParticipants {
      ref
      login
      nickname
      avatar
    }
    insertedAt
    replyToComment {
      ...CommentReferenceFields
    }
  }
`)

export const CommentPageInfo = graphql(`
  fragment CommentPageInfo on PageInfo {
    __typename
    hasPreviousPage
    hasNextPage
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
`)
