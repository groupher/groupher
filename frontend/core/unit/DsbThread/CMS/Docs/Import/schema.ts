import { graphql } from '~/graphql/authoring'

const job = graphql(`
  query ImportJob($community: String!, $jobId: ID!) {
    importJob(community: $community, jobId: $jobId) {
      ...ImportJobFields
    }
  }
`)

const start = graphql(`
  mutation StartDocImport($community: String!, $source: ImportSourceInput!, $commandId: ID!) {
    startDocImport(community: $community, source: $source, commandId: $commandId) {
      ...ImportJobFields
    }
  }
`)

const cancel = graphql(`
  mutation CancelDocImport($community: String!, $jobId: ID!) {
    cancelDocImport(community: $community, jobId: $jobId) {
      ...ImportJobFields
    }
  }
`)

const retry = graphql(`
  mutation RetryDocImport(
    $community: String!
    $jobId: ID!
    $retryGeneration: String!
    $commandId: ID!
  ) {
    retryDocImport(
      community: $community
      jobId: $jobId
      retryGeneration: $retryGeneration
      commandId: $commandId
    ) {
      ...ImportJobFields
    }
  }
`)

const selectTargets = graphql(`
  mutation SelectDocImportTargets(
    $community: String!
    $jobId: ID!
    $planRevision: Int!
    $targets: [ImportTargetInput!]!
    $decisions: [ImportDecisionInput!]!
  ) {
    selectDocImportTargets(
      community: $community
      jobId: $jobId
      planRevision: $planRevision
      targets: $targets
      decisions: $decisions
    ) {
      ...ImportJobFields
    }
  }
`)

const confirm = graphql(`
  mutation ConfirmDocImport(
    $community: String!
    $jobId: ID!
    $planRevision: Int!
    $commandId: ID!
    $decisions: [ImportDecisionInput!]!
  ) {
    confirmDocImport(
      community: $community
      jobId: $jobId
      planRevision: $planRevision
      commandId: $commandId
      decisions: $decisions
    ) {
      ...ImportJobFields
    }
  }
`)

const difference = graphql(`
  query DocImportDifference(
    $community: String!
    $jobId: ID!
    $planRevision: Int!
    $targetKey: String!
    $sourceCollectionKey: String!
    $nodeKey: String!
    $contentKey: String
  ) {
    docImportDifference(
      community: $community
      jobId: $jobId
      planRevision: $planRevision
      targetKey: $targetKey
      sourceCollectionKey: $sourceCollectionKey
      nodeKey: $nodeKey
      contentKey: $contentKey
    ) {
      articleTitle {
        ...DocImportComparisonFields
      }
      body {
        ...DocImportComparisonFields
      }
      navigation {
        ...DocImportComparisonFields
      }
      assets {
        ...DocImportComparisonFields
      }
    }
  }
`)

const sources = graphql(`
  query DocImportSources($community: String!) {
    docImportSources(community: $community) {
      connectionId
      platform
      repo
      branch
      contentRoot
      sourceKey
      status
      version
      actions
      mappings {
        sourceCollectionKey
        collectionId
        collectionSlug
        sourceRevision
        syncedAt
      }
    }
  }
`)

const checkSource = graphql(`
  mutation CheckDocImportSource(
    $community: String!
    $connectionId: ID!
    $version: String!
    $commandId: ID!
  ) {
    checkDocImportSource(
      community: $community
      connectionId: $connectionId
      version: $version
      commandId: $commandId
    ) {
      ...ImportJobFields
    }
  }
`)

const disconnectSource = graphql(`
  mutation DisconnectDocImportSource(
    $community: String!
    $connectionId: ID!
    $version: String!
    $commandId: ID!
  ) {
    disconnectDocImportSource(
      community: $community
      connectionId: $connectionId
      version: $version
      commandId: $commandId
    ) {
      connectionId
      version
      actions
    }
  }
`)

export default {
  difference,
  sources,
  checkSource,
  disconnectSource,
  job,
  start,
  cancel,
  retry,
  selectTargets,
  confirm,
}
