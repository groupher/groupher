import { graphql } from '~/graphql/authoring'

export const preview = graphql(`
  query DocsQueuePreview($community: String!, $collectionId: ID!, $articleId: ID, $versions: Json) {
    docsQueuePreview(
      community: $community
      collectionId: $collectionId
      articleId: $articleId
      versions: $versions
    )
  }
`)
export const diff = graphql(`
  query DocsApprovalDiff(
    $community: String!
    $collectionId: ID!
    $articleId: ID
    $versions: Json
    $baseline: DocsDiffBaseline
  ) {
    docsApprovalDiff(
      community: $community
      collectionId: $collectionId
      articleId: $articleId
      versions: $versions
      baseline: $baseline
    )
  }
`)
export const releases = graphql(`
  query DocsReleaseHistory($community: String!, $collectionId: ID!, $beforeId: Int) {
    docsReleaseHistory(community: $community, collectionId: $collectionId, beforeId: $beforeId)
  }
`)
export const release = graphql(`
  query DocsReleaseDetail(
    $community: String!
    $collectionId: ID!
    $releaseId: Int!
    $articleId: ID
  ) {
    docsReleaseDetail(
      community: $community
      collectionId: $collectionId
      releaseId: $releaseId
      articleId: $articleId
    )
  }
`)
export const snapshots = graphql(`
  query DocsSnapshotHistory(
    $community: String!
    $collectionId: ID!
    $articleId: ID!
    $snapshotId: ID
    $cursor: Json
  ) {
    docsSnapshotHistory(
      community: $community
      collectionId: $collectionId
      articleId: $articleId
      snapshotId: $snapshotId
      cursor: $cursor
    )
  }
`)
export const articleEvents = graphql(`
  query ArticleHistoryEvents($articleId: ID!, $pagi: Json, $actorId: ID) {
    pagedArticleEvents(articleId: $articleId, pagi: $pagi, actorId: $actorId)
  }
`)
export const articleEvent = graphql(`
  query ArticleHistoryEvent($articleId: ID!, $eventId: ID!, $pagi: Json) {
    articleEvent(articleId: $articleId, eventId: $eventId, pagi: $pagi)
  }
`)
export const articleDiff = graphql(`
  query ArticleHistoryDiff(
    $articleId: ID!
    $before: ArticleVersionRefInput!
    $after: ArticleVersionRefInput!
  ) {
    articleDiff(articleId: $articleId, before: $before, after: $after)
  }
`)
export const notices = graphql(`
  query DocsPublicationNotices($community: String!, $collectionId: ID!) {
    docsPublicationNotices(community: $community, collectionId: $collectionId)
  }
`)
export const configure = graphql(`
  mutation ConfigureDocsQueue(
    $community: String!
    $collectionId: ID!
    $approvalPolicyRevision: Int!
    $approvalRequired: Boolean!
    $allowSelfApproval: Boolean!
    $commandId: ID!
  ) {
    configureDocsQueue(
      community: $community
      collectionId: $collectionId
      approvalPolicyRevision: $approvalPolicyRevision
      approvalRequired: $approvalRequired
      allowSelfApproval: $allowSelfApproval
      commandId: $commandId
    )
  }
`)
export const approve = graphql(`
  mutation ApproveDocsQueue(
    $community: String!
    $collectionId: ID!
    $queueRevision: Int!
    $commandId: ID!
  ) {
    approveDocsQueue(
      community: $community
      collectionId: $collectionId
      queueRevision: $queueRevision
      commandId: $commandId
    ) {
      approvalId
      queueRevision
    }
  }
`)

export const policy = graphql(`
  query DocsQueuePolicy($community: String!, $collectionId: ID!) {
    docsQueuePolicy(community: $community, collectionId: $collectionId)
  }
`)

export const restore = graphql(`
  mutation RestoreDocsSnapshot(
    $community: String!
    $collectionId: ID!
    $articleId: ID!
    $snapshotId: ID!
    $workingCopyId: ID
    $revision: Int
    $commandId: ID!
  ) {
    restoreDocsSnapshot(
      community: $community
      collectionId: $collectionId
      articleId: $articleId
      snapshotId: $snapshotId
      workingCopyId: $workingCopyId
      revision: $revision
      commandId: $commandId
    ) {
      workingCopyId
      revision
    }
  }
`)
