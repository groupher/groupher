import { graphql } from '~/graphql/authoring'

export const postSubscriptionChoice = graphql(`
  query PostSubscriptionChoice($article: ArticlePathInput!, $option: PostSubscriptionOption!) {
    postSubscriptionChoice(article: $article, option: $option) {
      scopeRef
      current {
        subscriptionId
        revision
        paused
        emailEnabled
      }
    }
  }
`)

export const updatePostSubscription = graphql(`
  mutation UpdatePostSubscription(
    $article: ArticlePathInput!
    $option: PostSubscriptionOption!
    $scopeRef: ID!
    $commandId: ID!
    $action: CommunitySubscriptionAction!
    $subscriptionId: ID!
    $revision: Int!
  ) {
    updatePostSubscription(
      article: $article
      option: $option
      scopeRef: $scopeRef
      commandId: $commandId
      action: $action
      subscriptionId: $subscriptionId
      revision: $revision
    ) {
      receipt {
        subscriptionId
        revision
      }
      current {
        subscriptionId
        revision
        paused
        emailEnabled
      }
    }
  }
`)

export const ticketSubscriptionChoice = graphql(`
  query TicketSubscriptionChoice($community: String!, $innerId: Int!) {
    ticketSubscriptionChoice(community: $community, innerId: $innerId) {
      scopeRef
      current {
        subscriptionId
        revision
        paused
        emailEnabled
      }
    }
  }
`)

export const updateTicketSubscription = graphql(`
  mutation UpdateTicketSubscription(
    $community: String!
    $innerId: Int!
    $scopeRef: ID!
    $commandId: ID!
    $action: CommunitySubscriptionAction!
    $subscriptionId: ID!
    $revision: Int!
  ) {
    updateTicketSubscription(
      community: $community
      innerId: $innerId
      scopeRef: $scopeRef
      commandId: $commandId
      action: $action
      subscriptionId: $subscriptionId
      revision: $revision
    ) {
      receipt {
        subscriptionId
        revision
      }
      current {
        subscriptionId
        revision
        paused
        emailEnabled
      }
    }
  }
`)
