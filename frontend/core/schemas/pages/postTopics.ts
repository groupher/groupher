import { graphql } from '~/graphql/authoring'

export const ownPostTopics = graphql(`
  query OwnPostTopics($community: String!) {
    ownPostTopics(community: $community) {
      subscriptionId
      conditionId
      revision
      paused
      emailEnabled
      keyword
      field
    }
  }
`)

export const updatePostTopic = graphql(`
  mutation UpdatePostTopic(
    $community: String!
    $commandId: ID!
    $action: CommunitySubscriptionAction!
    $subscriptionId: ID!
    $conditionId: ID!
    $revision: Int!
    $keyword: String
    $field: PostTopicField
  ) {
    updatePostTopic(
      community: $community
      commandId: $commandId
      action: $action
      subscriptionId: $subscriptionId
      conditionId: $conditionId
      revision: $revision
      keyword: $keyword
      field: $field
    ) {
      current {
        subscriptionId
        conditionId
        revision
        paused
        emailEnabled
        keyword
        field
      }
      receipt {
        subscriptionId
        conditionId
        revision
      }
    }
  }
`)
