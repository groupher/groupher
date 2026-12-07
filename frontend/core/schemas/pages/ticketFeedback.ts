import { graphql } from '~/graphql/authoring'

export const feedbackParticipation = graphql(`
  fragment FeedbackParticipationFields on FeedbackParticipation {
    state
    participantsCount
    membershipRevision
    previewUsers {
      ref
      login
      nickname
      avatar
    }
  }
`)

export const feedbackBoundaries = graphql(`
  fragment FeedbackPageInfoFields on PageInfo {
    __typename
    hasNextPage
    ... on CursorPageInfo {
      endCursor
    }
  }
`)

export const feedbackSource = graphql(`
  fragment FeedbackSourceFields on FeedbackSource {
    sourceType
    sourceRef
    parentThread
    parentNumber
    parentSlug
    commentNumber
    canReadParticipants
    title
    upvotesCount
    commentsCount
    views
    reasons
    participation {
      state
      participantsCount
    }
  }
`)

export const ticketBoardFeedback = graphql(`
  query TicketBoardFeedback($community: String!) {
    ticketBoardFeedback(community: $community) {
      ticketsCount
      sourceCount
      participation {
        ...FeedbackParticipationFields
      }
    }
  }
`)

export const pagedTicketFeedbackSources = graphql(`
  query PagedTicketFeedbackSources($community: String!, $ticketNumber: Int, $pagi: PagiInput) {
    ticketFeedbackSources(community: $community, ticketNumber: $ticketNumber, pagi: $pagi) {
      state
      revision
      totalCount
      scopeParticipation {
        state
        participantsCount
      }
      entries {
        ...FeedbackSourceFields
      }
      pageInfo {
        ...FeedbackPageInfoFields
      }
    }
  }
`)

export const pagedTicketFeedbackParticipants = graphql(`
  query PagedTicketFeedbackParticipants(
    $community: String!
    $ticketNumber: Int
    $source: FeedbackSourceInput
    $reason: FeedbackReason
    $pagi: PagiInput
  ) {
    ticketFeedbackParticipants(
      community: $community
      ticketNumber: $ticketNumber
      source: $source
      reason: $reason
      pagi: $pagi
    ) {
      state
      revision
      totalCount
      entries {
        userRef
        login
        nickname
        avatar
        reasons
      }
      pageInfo {
        ...FeedbackPageInfoFields
      }
    }
  }
`)

export const pagedTicketFeedbackParticipantSources = graphql(`
  query PagedTicketFeedbackParticipantSources(
    $community: String!
    $ticketNumber: Int
    $source: FeedbackSourceInput
    $userRef: ID!
    $pagi: PagiInput
  ) {
    ticketFeedbackParticipantSources(
      community: $community
      ticketNumber: $ticketNumber
      source: $source
      userRef: $userRef
      pagi: $pagi
    ) {
      state
      revision
      totalCount
      entries {
        ...FeedbackSourceFields
      }
      pageInfo {
        ...FeedbackPageInfoFields
      }
    }
  }
`)

export const pagedTicketFeedbackSourceTickets = graphql(`
  query PagedTicketFeedbackSourceTickets(
    $community: String!
    $source: FeedbackSourceInput!
    $pagi: PagiInput
  ) {
    ticketFeedbackSourceTickets(community: $community, source: $source, pagi: $pagi) {
      state
      revision
      totalCount
      entries {
        innerId
        title
      }
      pageInfo {
        ...FeedbackPageInfoFields
      }
    }
  }
`)
