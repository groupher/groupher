import { graphql } from '~/graphql/authoring'

export const ImportJobFields = graphql(`
  fragment ImportJobFields on ImportJob {
    jobId
    status
    planRevision
    expiresAt
    progress
    targets
    sourceCollections
    plan
    errorCode
    retryGeneration
    retryable
    actions
  }
`)

export const DocImportComparisonFields = graphql(`
  fragment DocImportComparisonFields on DocImportComparison {
    base {
      status
      truncated
      value
    }
    source {
      status
      truncated
      value
    }
    local {
      status
      truncated
      value
    }
  }
`)
