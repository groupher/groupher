import type { TArticleStage } from '~/const/article'
import type { TMarkerValue } from '~/spec'

import type {
  SIDE_TREE_CHILD_MENU_ACTION,
  SIDE_TREE_GROUP_MENU_ACTION,
  SIDE_TREE_NODE_MENU_ACTION,
  SIDE_TREE_NODE_TYPE,
} from './constant'

export type TSideTreeNodeType = (typeof SIDE_TREE_NODE_TYPE)[keyof typeof SIDE_TREE_NODE_TYPE]

export type TSideTreeChildType = typeof SIDE_TREE_NODE_TYPE.PAGE | typeof SIDE_TREE_NODE_TYPE.LINK

export type TDocTreeNodePublishState = {
  status?: TArticleStage | null
  published: boolean
  publishedBefore?: boolean | null
  hasDraft?: boolean | null
  publicNodeId?: string | null
  publicDocId?: string | null
  hasUnpublishedChanges?: boolean | null
  lastPublishedAt?: string | null
  inCover?: boolean | null
  hiddenFromCover?: boolean | null
  pinnedToCover?: boolean | null
}

export type TDocTreeState = {
  hasUnpublishedChanges?: boolean | null
  stagedEventCount?: number | null
  baseSnapshotId?: string | null
  latestSnapshotId?: string | null
  latestReleaseId?: string | null
  latestReleaseNumber?: number | null
  revision?: number | null
}

export type TDocTreeEvent = {
  id: string
  seq?: number | null
  eventType: string
  payload?: Record<string, unknown> | null
  inversePayload?: Record<string, unknown> | null
  status?: string | null
  owner?: 'tree' | 'doc' | string | null
  docId?: string | null
  insertedAt?: string | null
}

type TSideTreePublishable = {
  publishState?: TDocTreeNodePublishState | null
}

export type TSideTreeGroup = {
  id: string
  /**
   * Logical id of the direct parent Tree node. This is not the row's physical
   * `id`; it points to the parent's stable `nodeId`.
   */
  parentNodeId: string
  type: typeof SIDE_TREE_NODE_TYPE.GROUP
  title: string
  marker?: TMarkerValue
  hidden?: boolean
  expanded?: boolean
  pages: readonly TSideTreeNavigationNode[]
} & TSideTreePublishable

export type TSideTreePage = {
  id: string
  type: typeof SIDE_TREE_NODE_TYPE.PAGE
  title?: string
  docId?: string | null
  workingCopyId?: string | null
  workingCopyRevision?: number | null
  path?: string
  href?: string
  marker?: TMarkerValue
  badge?: string
  hidden?: boolean
  unlisted?: boolean
} & TSideTreePublishable

export type TWorkspaceNode = {
  nodeId: string
  type: 'TAB' | 'GROUP' | 'PAGE' | 'LINK' | 'PIN'
  parentNodeId?: string | null
  index: number
  title: string
  href?: string | null
  docId?: string | null
  marker?: TMarkerValue | null
  badge?: string | null
  hidden: boolean
  unlisted?: boolean
  published: boolean
  workingCopyId?: string | null
  workingCopyRevision?: number | null
}

export type TSideTreeLink = {
  id: string
  type: typeof SIDE_TREE_NODE_TYPE.LINK
  title: string
  href: string
  marker?: TMarkerValue
  badge?: string
  hidden?: boolean
} & TSideTreePublishable

export type TSideTreePin = {
  id: string
  type: typeof SIDE_TREE_NODE_TYPE.PIN
  title: string
  href: string
  marker?: TMarkerValue
  hidden?: boolean
} & TSideTreePublishable

export type TSideTreeChild = TSideTreePage | TSideTreeLink
export type TSideTreeNavigationNode = TSideTreeGroup | TSideTreeChild
export type TSideTreeLinkInput = Pick<TSideTreeLink, 'href' | 'title'>

export type TEditingTarget =
  | { type: typeof SIDE_TREE_NODE_TYPE.PIN; pinId: string }
  | { type: typeof SIDE_TREE_NODE_TYPE.GROUP; groupId: string }
  | { type: TSideTreeChildType; groupId: string; childId: string }
  | null

export type TSideTreeChildMenuAction =
  (typeof SIDE_TREE_CHILD_MENU_ACTION)[keyof typeof SIDE_TREE_CHILD_MENU_ACTION]
export type TSideTreeGroupMenuAction =
  (typeof SIDE_TREE_GROUP_MENU_ACTION)[keyof typeof SIDE_TREE_GROUP_MENU_ACTION]
export type TSideTreeNodeMenuAction =
  (typeof SIDE_TREE_NODE_MENU_ACTION)[keyof typeof SIDE_TREE_NODE_MENU_ACTION]

export type TSideTreeController = {
  tabs: TSideTreeTab[]
  activeTabId: string | null
  pins: TSideTreePin[]
  groups: TSideTreeGroup[]
  treeState: TDocTreeState | null
  workspaceRevision: number | null
  queueRevision: number | null
  stagedEvents: TDocTreeEvent[]
  trashItems: TDocTreeTrashItem[]
  trashPageInfo?: import('~/spec').TGraphQLPagiPageInfo
  setTrashPage: (page: number) => void
  trashError: string | null
  trashLoading: boolean
  activeId: string | null
  editingTarget: TEditingTarget
  coverWarning: string | null
  deleteConfirmation: string | null
  finishDeleteConfirmation: (confirmed: boolean) => void
  activate: (id: string) => void
  addTab: () => void
  activateTab: (id: string) => void
  addPin: () => void
  deleteTab: (tabId: string) => void
  renameTab: (tabId: string, title: string) => void
  reorderTabs: (tabs: readonly TSideTreeTab[], movedTabId: string) => void
  addGroup: () => void
  addNestedGroup: (parentGroupId: string) => void
  addChild: (groupId: string, action: TSideTreeChildMenuAction) => void
  clearCoverWarning: () => void
  deleteGroup: (groupId: string) => void
  toggleGroup: (groupId: string) => void
  toggleCoverGroup: (groupId: string, inCover: boolean) => void
  renameGroup: (groupId: string, title: string) => void
  renameChild: (groupId: string, childId: string, title: string) => void
  renameLink: (groupId: string, childId: string, input: TSideTreeLinkInput) => void
  savePin: (pinId: string, input: TSideTreeLinkInput) => void
  deletePin: (pinId: string) => void
  cancelEdit: () => void
  edit: (target: TEditingTarget) => void
  handleChildAction: (groupId: string, childId: string, action: TSideTreeNodeMenuAction) => void
  updateChildStyle: (groupId: string, childId: string, marker: TSideTreeChild['marker']) => void
  updatePinStyle: (pinId: string, marker: TSideTreePin['marker']) => void
  patchChild: (childId: string, patch: Partial<TSideTreeChild>) => void
  reload: () => void
  reloadTrash: () => void
  reorderGroups: (groups: readonly TSideTreeGroup[], activeNodeId: string) => void
}

export type TDocTreeNodeDTO = {
  /**
   * Stable logical `node_id` exposed by GraphQL. The physical database row
   * `id` is intentionally not exposed to frontend Tree code.
   */
  id: string
  /** Direct parent's logical `node_id`, never the parent's physical row `id`. */
  parentNodeId?: string | null
  docId?: string | null
  workingCopyId?: string | null
  workingCopyRevision?: number | null
  type:
    | TSideTreeGroup['type']
    | TSideTreeChild['type']
    | 'tab'
    | 'pin'
    | 'TAB'
    | 'GROUP'
    | 'PAGE'
    | 'LINK'
    | 'PIN'
  title?: string | null
  index?: number | null
  href?: string | null
  marker?: TSideTreeChild['marker'] | null
  badge?: string | null
  hidden?: boolean | null
  publishState?: TDocTreeNodePublishState | null
  groups?: TDocTreeNodeDTO[] | null
  pages?: TDocTreeNodeDTO[] | null
  pins?: TDocTreeNodeDTO[] | null
}

export type TSideTreeTab = {
  id: string
  title: string
  pins: TSideTreePin[]
  /** Direct child Groups below this Tab. */
  groups: TSideTreeGroup[]
}

export type TDocTreeMutationPayload = {
  revision: number
  treeState?: TDocTreeState | null
  conflict?: boolean | null
  node?: TDocTreeNodeDTO | null
  affectedNodes?: TDocTreeNodeDTO[] | null
}

export type TDocTreeMutationData = Record<string, TDocTreeMutationPayload | null | undefined>

export type TDocTreeTrashItem = {
  id: string
  thread: 'DOC'
  status: 'PENDING' | 'EFFECTIVE'
  publicVisible: boolean
  recordRevision: string
  createdAt: string
  treePath: { nodeId: string; title: string }[]
  pendingMemberCount: number
  removedMemberCount: number
  canRestore: boolean
  canPurge: boolean
  nodeId?: string | null
  docId?: string | null
  type?: string | null
  title?: string | null
  deletedFromParentNodeId?: string | null
  deletedFromIndex?: number | null
}

export type TDocTreeTrashMember = {
  id: string
  articleId: string
  bindingInstanceId: string
  bindingActive: boolean
  canUnbind: boolean
  title?: string | null
  deletionStatus: 'PENDING' | 'EFFECTIVE'
  removedFromPublic: boolean
}

export type TDocTreeTrashMembersData = {
  communityArticleTrash?: {
    id: string
    recordRevision: string
    pagedMembers?: import('~/spec').TPagiPage<TDocTreeTrashMember> | null
  } | null
}

export type TDocTreeTrashData = {
  communityArticleTrashItems?: import('~/spec').TPagiPage<TDocTreeTrashItem> | null
}

export type TDocTreeInitialData = {
  revision: number
  treeState?: TDocTreeState | null
  stagedEvents?: TDocTreeEvent[] | null
  tabs: TDocTreeNodeDTO[]
}
