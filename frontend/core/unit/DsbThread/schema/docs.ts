import { graphql } from '~/graphql/authoring'

export const docsPostPublishConflict = graphql(`
  query DocsPostPublishConflict($community: String!, $collectionId: ID!, $articleId: ID!) {
    docsPostPublishConflict(
      community: $community
      collectionId: $collectionId
      articleId: $articleId
    ) {
      publicSnapshotId
      workingCopyId
      defaultRevision
    }
  }
`)

export const resolveDocsPostPublish = graphql(`
  mutation ResolveDocsPostPublish(
    $community: String!
    $collectionId: ID!
    $articleId: ID!
    $workingCopyId: ID!
    $defaultRevision: Int!
    $publicSnapshotId: ID!
    $choices: [DocsMergeChoiceInput!]!
    $commandId: ID!
  ) {
    resolveDocsPostPublish(
      community: $community
      collectionId: $collectionId
      articleId: $articleId
      workingCopyId: $workingCopyId
      defaultRevision: $defaultRevision
      publicSnapshotId: $publicSnapshotId
      choices: $choices
      commandId: $commandId
    ) {
      workingCopyRevision
      conflictFields
    }
  }
`)

export const saveDocsQueueCopy = graphql(`
  mutation SaveDocsQueueCopy(
    $community: String!
    $collectionId: ID!
    $articleId: ID!
    $queueRevision: Int!
    $workingCopyRevision: Int!
    $title: String!
    $subtitle: String!
    $slug: String!
    $bodyBag: ArtimentBodyBagInput!
    $commandId: ID!
  ) {
    saveDocsQueueCopy(
      community: $community
      collectionId: $collectionId
      articleId: $articleId
      queueRevision: $queueRevision
      workingCopyRevision: $workingCopyRevision
      title: $title
      subtitle: $subtitle
      slug: $slug
      bodyBag: $bodyBag
      commandId: $commandId
    ) {
      queueRevision
      workingCopyRevision
    }
  }
`)

export const mergeDocsQueueCopy = graphql(`
  mutation MergeDocsQueueCopy(
    $community: String!
    $collectionId: ID!
    $articleId: ID!
    $queueRevision: Int!
    $defaultRevision: Int!
    $workingCopyRevision: Int!
    $choices: [DocsMergeChoiceInput!]!
    $commandId: ID!
  ) {
    mergeDocsQueueCopy(
      community: $community
      collectionId: $collectionId
      articleId: $articleId
      queueRevision: $queueRevision
      defaultRevision: $defaultRevision
      workingCopyRevision: $workingCopyRevision
      choices: $choices
      commandId: $commandId
    ) {
      queueRevision
      workingCopyRevision
      conflict {
        fields
        queueRevision
        defaultRevision
        workingCopyRevision
      }
    }
  }
`)

export const docsWorkspaceTree = graphql(`
  query DocsWorkspaceTree($community: String!, $collectionId: ID!) {
    docsWorkspaceTree(community: $community, collectionId: $collectionId) {
      treeRevision
      queueRevision
      nodes {
        nodeId
        type
        parentNodeId
        index
        title
        href
        docId
        marker
        badge
        hidden
        unlisted
        published
        workingCopyId
        workingCopyRevision
      }
    }
  }
`)

export const docsEditor = graphql(`
  query DocsEditor($community: String!, $collectionId: ID!, $articleId: ID!) {
    docsEditor(community: $community, collectionId: $collectionId, articleId: $articleId) {
      workingCopy {
        id
        articleId
        scopeType
        revision
        title
        slug
        bodyJson
        threadFields
        insertedAt
        updatedAt
      }
      publicSnapshot {
        id
        articleId
        title
        slug
        bodyJson
        threadFields
      }
    }
  }
`)

export const beginDocsEdit = graphql(`
  mutation BeginDocsEdit(
    $community: String!
    $collectionId: ID!
    $articleId: ID!
    $publicSnapshotId: ID!
    $commandId: ID!
  ) {
    beginDocsEdit(
      community: $community
      collectionId: $collectionId
      articleId: $articleId
      publicSnapshotId: $publicSnapshotId
      commandId: $commandId
    ) {
      workingCopyId
      revision
    }
  }
`)

export const docsWorkingCopies = graphql(`
  query DocsWorkingCopies($community: String!, $articleId: ID!) {
    articleWorkingCopies(community: $community, articleId: $articleId) {
      id
      articleId
      scopeType
      revision
      title
      slug
      digest
      bodyJson
      threadFields
      insertedAt
      updatedAt
    }
  }
`)

export const duplicateDocsWorkspaceNode = graphql(`
  mutation DuplicateDocsWorkspaceNode(
    $community: String!
    $collectionId: ID!
    $commandId: ID!
    $treeRevision: Int!
    $nodeId: ID!
  ) {
    duplicateDocsWorkspaceNode(
      community: $community
      collectionId: $collectionId
      commandId: $commandId
      treeRevision: $treeRevision
      nodeId: $nodeId
    ) {
      nodeId
      articleId
      workingCopyId
      treeRevision
    }
  }
`)

export const createDocsWorkspaceNode = graphql(`
  mutation CreateDocsWorkspaceNode(
    $community: String!
    $collectionId: ID!
    $commandId: ID!
    $treeRevision: Int!
    $parentNodeId: ID
    $input: DocsWorkspaceNodeInput!
  ) {
    createDocsWorkspaceNode(
      community: $community
      collectionId: $collectionId
      commandId: $commandId
      treeRevision: $treeRevision
      parentNodeId: $parentNodeId
      input: $input
    ) {
      nodeId
      articleId
      workingCopyId
      treeRevision
    }
  }
`)

export const updateDocsWorkspaceNode = graphql(`
  mutation UpdateDocsWorkspaceNode(
    $community: String!
    $collectionId: ID!
    $commandId: ID!
    $treeRevision: Int!
    $nodeId: ID!
    $patch: DocsWorkspaceNodePatchInput!
  ) {
    updateDocsWorkspaceNode(
      community: $community
      collectionId: $collectionId
      commandId: $commandId
      treeRevision: $treeRevision
      nodeId: $nodeId
      patch: $patch
    ) {
      treeRevision
    }
  }
`)

export const moveDocsWorkspaceNode = graphql(`
  mutation MoveDocsWorkspaceNode(
    $community: String!
    $collectionId: ID!
    $commandId: ID!
    $treeRevision: Int!
    $nodeId: ID!
    $parentNodeId: ID
    $position: Int!
  ) {
    moveDocsWorkspaceNode(
      community: $community
      collectionId: $collectionId
      commandId: $commandId
      treeRevision: $treeRevision
      nodeId: $nodeId
      parentNodeId: $parentNodeId
      position: $position
    ) {
      treeRevision
    }
  }
`)

export const docsWorkspaceDeletePreview = graphql(`
  query DocsWorkspaceDeletePreview(
    $community: String!
    $collectionId: ID!
    $treeRevision: Int!
    $queueRevision: Int!
    $nodeId: ID!
  ) {
    docsWorkspaceDeletePreview(
      community: $community
      collectionId: $collectionId
      treeRevision: $treeRevision
      queueRevision: $queueRevision
      nodeId: $nodeId
    ) {
      requiresConfirmation
      publicCount
      draftCount
      confirmation {
        formatVersion
        hash
      }
      documents {
        articleId
        exclusiveFields
      }
    }
  }
`)

export const deleteDocsWorkspaceNode = graphql(`
  mutation DeleteDocsWorkspaceNode(
    $community: String!
    $collectionId: ID!
    $commandId: ID!
    $treeRevision: Int!
    $queueRevision: Int!
    $nodeId: ID!
    $confirmation: DocsDiscardConfirmationInput
  ) {
    deleteDocsWorkspaceNode(
      community: $community
      collectionId: $collectionId
      commandId: $commandId
      treeRevision: $treeRevision
      queueRevision: $queueRevision
      nodeId: $nodeId
      confirmation: $confirmation
    ) {
      trashActionId
      treeRevision
      queueRevision
    }
  }
`)

export const restoreDocsWorkspaceNode = graphql(`
  mutation RestoreDocsWorkspaceNode(
    $community: String!
    $collectionId: ID!
    $commandId: ID!
    $treeRevision: Int!
    $queueRevision: Int!
    $trashActionId: ID!
    $recordRevision: String!
    $targetParentNodeId: ID
    $targetIndex: Int
  ) {
    restoreDocsWorkspaceNode(
      community: $community
      collectionId: $collectionId
      commandId: $commandId
      treeRevision: $treeRevision
      queueRevision: $queueRevision
      trashActionId: $trashActionId
      recordRevision: $recordRevision
      targetParentNodeId: $targetParentNodeId
      targetIndex: $targetIndex
    ) {
      nodeId
      treeRevision
      queueRevision
    }
  }
`)

export const purgeDocsWorkspaceTrash = graphql(`
  mutation PurgeDocsWorkspaceTrash(
    $community: String!
    $collectionId: ID!
    $commandId: ID!
    $queueRevision: Int!
    $trashActionId: ID!
  ) {
    purgeDocsWorkspaceTrash(
      community: $community
      collectionId: $collectionId
      commandId: $commandId
      queueRevision: $queueRevision
      trashActionId: $trashActionId
    ) {
      done
    }
  }
`)

export const enqueueDocs = graphql(`
  mutation EnqueueDocs(
    $community: String!
    $collectionId: ID!
    $commandId: ID!
    $queueRevision: Int!
    $entries: [DocsQueueEntryInput!]!
  ) {
    enqueueDocs(
      community: $community
      collectionId: $collectionId
      commandId: $commandId
      queueRevision: $queueRevision
      entries: $entries
    ) {
      queueRevision
    }
  }
`)

export const enqueueDocsNavigation = graphql(`
  mutation EnqueueDocsNavigation(
    $community: String!
    $collectionId: ID!
    $treeRevision: Int!
    $queueRevision: Int!
    $nodeIds: [ID!]!
    $commandId: ID!
  ) {
    enqueueDocsNavigation(
      community: $community
      collectionId: $collectionId
      treeRevision: $treeRevision
      queueRevision: $queueRevision
      nodeIds: $nodeIds
      commandId: $commandId
    ) {
      queueRevision
    }
  }
`)

export const docsDequeuePreview = graphql(`
  query DocsDequeuePreview(
    $community: String!
    $collectionId: ID!
    $queueRevision: Int!
    $articleIds: [ID!]!
  ) {
    docsDequeuePreview(
      community: $community
      collectionId: $collectionId
      queueRevision: $queueRevision
      articleIds: $articleIds
    ) {
      requiresConfirmation
      confirmation {
        formatVersion
        hash
      }
      documents {
        articleId
        exclusiveFields
      }
    }
  }
`)

export const dequeueDocs = graphql(`
  mutation DequeueDocs(
    $community: String!
    $collectionId: ID!
    $commandId: ID!
    $queueRevision: Int!
    $articleIds: [ID!]!
    $confirmation: DocsDiscardConfirmationInput
  ) {
    dequeueDocs(
      community: $community
      collectionId: $collectionId
      commandId: $commandId
      queueRevision: $queueRevision
      articleIds: $articleIds
      confirmation: $confirmation
    ) {
      queueRevision
    }
  }
`)

export const docsPublishQueue = graphql(`
  query DocsPublishQueue($community: String!, $collectionId: ID!) {
    docsPublishQueue(community: $community, collectionId: $collectionId) {
      collectionId
      queueId
      revision
      approvalRequired
      allowSelfApproval
      approvalPolicyRevision
      approvalStatus
      articles {
        articleId
        workingCopyId
        revision
        title
      }
      treeChanges {
        nodeId
        changeType
        target
      }
    }
  }
`)

export const docsImpact = graphql(`
  query DocsImpact($community: String!, $collectionId: ID!, $articleIds: [ID!]) {
    docsImpact(community: $community, collectionId: $collectionId, articleIds: $articleIds) {
      token
      public
      willBePublic
      publicArticleIds
      articleIds
      locations
    }
  }
`)

export const mirrorDocsPage = graphql(`
  mutation MirrorDocsPage(
    $community: String!
    $collectionId: ID!
    $treeRevision: Int!
    $parentNodeId: ID!
    $articleId: ID!
    $sourceCommunity: String!
    $sourceCollectionId: ID!
    $commandId: ID!
  ) {
    mirrorDocsPage(
      community: $community
      collectionId: $collectionId
      treeRevision: $treeRevision
      parentNodeId: $parentNodeId
      articleId: $articleId
      sourceCommunity: $sourceCommunity
      sourceCollectionId: $sourceCollectionId
      commandId: $commandId
    ) {
      nodeId
      articleId
      treeRevision
    }
  }
`)

export const unbindDocsPage = graphql(`
  mutation UnbindDocsPage(
    $community: String!
    $collectionId: ID!
    $articleId: ID!
    $bindingInstanceId: ID!
    $sourceCommunity: String!
    $sourceCollectionId: ID!
    $commandId: ID!
  ) {
    unbindDocsPage(
      community: $community
      collectionId: $collectionId
      articleId: $articleId
      bindingInstanceId: $bindingInstanceId
      sourceCommunity: $sourceCommunity
      sourceCollectionId: $sourceCollectionId
      commandId: $commandId
    ) {
      done
    }
  }
`)

export const releaseDocsQueue = graphql(`
  mutation ReleaseDocsQueue(
    $community: String!
    $collectionId: ID!
    $commandId: ID!
    $queueRevision: Int!
    $impactToken: String
  ) {
    releaseDocsQueue(
      community: $community
      collectionId: $collectionId
      commandId: $commandId
      queueRevision: $queueRevision
      impactToken: $impactToken
    ) {
      releaseId
      queueRevision
    }
  }
`)

export const communityDocTrashItems = graphql(`
  query PagedCommunityArticleTrash(
    $communityRef: String!
    $collectionId: ID!
    $thread: CommunityArticleTrashThread!
    $pagi: PagiInput
  ) {
    communityArticleTrashItems(
      communityRef: $communityRef
      collectionId: $collectionId
      thread: $thread
      pagi: $pagi
    ) {
      entries {
        id
        thread
        status
        publicVisible
        recordRevision
        createdAt
        ... on CommunityDocTreeTrashItem {
          treePath {
            nodeId
            title
          }
          pendingMemberCount
          removedMemberCount
          canRestore
          canPurge
          title
          nodeId
          docId
          type
          deletedFromParentNodeId
          deletedFromIndex
        }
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

export const communityDocTrashMembers = graphql(`
  query PagedCommunityDocTrashMembers(
    $communityRef: String!
    $collectionId: ID!
    $thread: CommunityArticleTrashThread!
    $id: ID!
    $pagi: PagiInput
    $recordRevision: String
  ) {
    communityArticleTrash(
      communityRef: $communityRef
      collectionId: $collectionId
      thread: $thread
      id: $id
    ) {
      id
      recordRevision
      ... on CommunityDocTreeTrashItem {
        pagedMembers(pagi: $pagi, recordRevision: $recordRevision) {
          entries {
            id
            title
            articleId
            bindingInstanceId
            bindingActive
            canUnbind
            deletionStatus
            removedFromPublic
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
    }
  }
`)

export const addDocCoverCard = graphql(`
  mutation addDocCoverCard(
    $commandId: ID!
    $community: String!
    $collectionId: ID!
    $groupNodeId: ID!
  ) {
    addDocCoverCard(
      commandId: $commandId
      community: $community
      collectionId: $collectionId
      groupNodeId: $groupNodeId
    ) {
      id
      index
      appearance
    }
  }
`)

export const removeDocCoverCard = graphql(`
  mutation removeDocCoverCard(
    $commandId: ID!
    $community: String!
    $collectionId: ID!
    $groupNodeId: ID!
  ) {
    removeDocCoverCard(
      commandId: $commandId
      community: $community
      collectionId: $collectionId
      groupNodeId: $groupNodeId
    ) {
      id
      index
      appearance
    }
  }
`)

export const reorderDocCoverCards = graphql(`
  mutation reorderDocCoverCards(
    $commandId: ID!
    $community: String!
    $collectionId: ID!
    $ids: [ID!]!
  ) {
    reorderDocCoverCards(
      commandId: $commandId
      community: $community
      collectionId: $collectionId
      ids: $ids
    ) {
      done
    }
  }
`)

export const pinDocToCover = graphql(`
  mutation pinDocToCover($commandId: ID!, $community: String!, $collectionId: ID!, $nodeId: ID!) {
    pinDocToCover(
      commandId: $commandId
      community: $community
      collectionId: $collectionId
      nodeId: $nodeId
    ) {
      nodeId
      index
      appearance
    }
  }
`)

export const unpinDocFromCover = graphql(`
  mutation unpinDocFromCover(
    $commandId: ID!
    $community: String!
    $collectionId: ID!
    $nodeId: ID!
  ) {
    unpinDocFromCover(
      commandId: $commandId
      community: $community
      collectionId: $collectionId
      nodeId: $nodeId
    ) {
      nodeId
    }
  }
`)

export const reorderDocCoverPinnedDocs = graphql(`
  mutation reorderDocCoverPinnedDocs(
    $commandId: ID!
    $community: String!
    $collectionId: ID!
    $nodeIds: [ID!]!
  ) {
    reorderDocCoverPinnedDocs(
      commandId: $commandId
      community: $community
      collectionId: $collectionId
      nodeIds: $nodeIds
    ) {
      done
    }
  }
`)

export const updateDocCoverCardAppearance = graphql(`
  mutation updateDocCoverCardAppearance(
    $commandId: ID!
    $community: String!
    $collectionId: ID!
    $id: ID!
    $appearance: Json!
  ) {
    updateDocCoverCardAppearance(
      commandId: $commandId
      community: $community
      collectionId: $collectionId
      id: $id
      appearance: $appearance
    ) {
      id
      appearance
    }
  }
`)

export const updatePinnedDocAppearance = graphql(`
  mutation updatePinnedDocAppearance(
    $commandId: ID!
    $community: String!
    $collectionId: ID!
    $nodeId: ID!
    $appearance: Json!
  ) {
    updatePinnedDocAppearance(
      commandId: $commandId
      community: $community
      collectionId: $collectionId
      nodeId: $nodeId
      appearance: $appearance
    ) {
      nodeId
      appearance
    }
  }
`)

export default {
  docsPostPublishConflict,
  resolveDocsPostPublish,
  saveDocsQueueCopy,
  mergeDocsQueueCopy,
  docsWorkspaceTree,
  docsWorkingCopies,
  docsEditor,
  beginDocsEdit,
  duplicateDocsWorkspaceNode,
  createDocsWorkspaceNode,
  updateDocsWorkspaceNode,
  moveDocsWorkspaceNode,
  docsWorkspaceDeletePreview,
  deleteDocsWorkspaceNode,
  restoreDocsWorkspaceNode,
  purgeDocsWorkspaceTrash,
  enqueueDocs,
  enqueueDocsNavigation,
  docsDequeuePreview,
  dequeueDocs,
  docsPublishQueue,
  docsImpact,
  mirrorDocsPage,
  unbindDocsPage,
  releaseDocsQueue,
  communityDocTrashItems,
  communityDocTrashMembers,
  addDocCoverCard,
  removeDocCoverCard,
  reorderDocCoverCards,
  pinDocToCover,
  unpinDocFromCover,
  reorderDocCoverPinnedDocs,
  updateDocCoverCardAppearance,
  updatePinnedDocAppearance,
}
