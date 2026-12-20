import { graphql } from '~/graphql/authoring'

export const articleStatsFields = graphql(`
  fragment ArticleStatsFields on ArticleStats {
    community
    thread
    innerId
    views
    viewsRevision
    upvotesCount
    commentsCount
    collectsCount
    commentsParticipants {
      ref
      login
      nickname
      avatar
    }
    commentsParticipantsCount
    interactionRevision
    commentsRevision
    emotionCounts {
      type
      count
    }
    snapshotAt
  }
`)

export const articleInteractionStateFields = graphql(`
  fragment ArticleInteractionStateFields on ArticleInteractionState {
    community
    thread
    innerId
    interactionRevision
    viewerHasUpvoted
    publishedUpvotesCount
    publishedViewerHasUpvoted
    viewerHasCollected
    collectRevision
    publishedCollectsCount
    publishedViewerHasCollected
    emotionStates {
      type
      revision
      publishedCount
      viewerHasReacted
      publishedViewerHasReacted
    }
    viewerEmotion
  }
`)

export const articleStats = graphql(`
  "Current public Article headline stats for one Community/thread batch"
  query ArticleStats($community: String!, $thread: Thread!, $innerIds: [ID!]!) {
    articleStats(community: $community, thread: $thread, innerIds: $innerIds) {
      ...ArticleStatsFields
      participation {
        count
        coverageFrom
      }
    }
  }
`)
