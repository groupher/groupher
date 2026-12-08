import type { TTransKey } from '~/spec'

export const ACTION_SNACKBAR_WIDTH = 'w-fit'
export const ACTION_SNACKBAR_LAYOUT_TRANSITION = {
  type: 'spring',
  duration: 0.3,
  bounce: 0,
} as const

export const TREE_ACTION_LABEL_KEY = {
  TAB: 'dsb.doc.action.tab',
  TAB_ADDED: 'dsb.doc.action.tab_added',
  GROUP: 'dsb.doc.action.group',
} as const satisfies Record<string, TTransKey>

export const DOC_ACTION_LABEL_KEY = {
  INFO: 'dsb.doc.action.info',
  DIFF: 'dsb.doc.action.version_history',
  IMPORT: 'dsb.doc.action.import_content',
  CHECK: 'dsb.doc.action.check_quality',
  COMMENT: 'dsb.doc.action.comment',
  MORE: 'dsb.doc.action.more_actions',
} as const satisfies Record<string, TTransKey>

export const SAVE_ACTION_LABEL_KEY = {
  SAVED: 'dsb.doc.save.saved',
  UNSAVED: 'dsb.doc.save.unsaved',
  SYNCING: 'dsb.doc.save.syncing',
  SAVE_FAILED: 'dsb.doc.save.failed',
  PUBLISH: 'dsb.doc.save.publish',
  RESTORE: 'dsb.doc.save.restore',
  APPLY_CHANGES: 'dsb.doc.save.apply_changes',
  REVIEW_CHANGES: 'dsb.doc.save.review_changes',
  PUBLISH_CURRENT: 'dsb.doc.save.publish_current',
  PUBLISH_OPTIONS: 'dsb.doc.save.publish_options',
  PUBLISH_OPTIONS_CLOSE: 'dsb.doc.save.publish_options_close',
  PUBLISH_CHECKLIST: 'dsb.doc.save.publish_checklist',
  PUBLISH_WITH_COVER_SYNC: 'dsb.doc.save.publish_with_cover_sync',
  PUBLISH_WITH_COVER_SYNC_DESC: 'dsb.doc.save.publish_with_cover_sync_desc',
  PUBLISH_DOC_ONLY: 'dsb.doc.save.publish_doc_only',
  PUBLISH_DOC_ONLY_DESC: 'dsb.doc.save.publish_doc_only_desc',
  PUBLISH_ALL_UNPUBLISHED: 'dsb.doc.save.publish_all_unpublished',
  PUBLISH_ALL_UNPUBLISHED_DESC: 'dsb.doc.save.publish_all_unpublished_desc',
  PUBLISHING: 'dsb.doc.save.publishing',
  PUBLISHED: 'dsb.doc.save.published',
  RESTORED: 'dsb.doc.save.restored',
  APPLIED_CHANGES: 'dsb.doc.save.applied_changes',
  PUBLISHED_ALL_UNPUBLISHED: 'dsb.doc.save.published_all_unpublished',
  PUBLISH_FAILED: 'dsb.doc.save.publish_failed',
  PUBLISH_DOC_CHANGES: 'dsb.doc.save.publish_doc_changes',
  PUBLISH_TREE_CHANGES: 'dsb.doc.save.publish_tree_changes',
  PUBLISH_NO_CHANGES: 'dsb.doc.save.publish_no_changes',
  PUBLISH_WILL_PUBLISH: 'dsb.doc.save.publish_will_publish',
  PUBLISH_WILL_RESTORE: 'dsb.doc.save.publish_will_restore',
  PUBLISH_KEPT_DRAFT: 'dsb.doc.save.publish_kept_draft',
  TREE_CHANGE_CHECKING: 'dsb.doc.save.tree_change_checking',
  TREE_CHANGE_DETECTED: 'dsb.doc.save.tree_change_detected',
  TREE_CHANGE_PENDING: 'dsb.doc.save.tree_change_pending',
  TREE_CHANGES_PENDING: 'dsb.doc.save.tree_changes_pending',
} as const satisfies Record<string, TTransKey>

export const SAVE_STATUS_LABEL = {
  idle: SAVE_ACTION_LABEL_KEY.SAVED,
  saved: SAVE_ACTION_LABEL_KEY.SAVED,
  dirty: SAVE_ACTION_LABEL_KEY.UNSAVED,
  saving: SAVE_ACTION_LABEL_KEY.SYNCING,
  error: SAVE_ACTION_LABEL_KEY.SAVE_FAILED,
} as const

export const DOC_INFO_LABEL_KEY = {
  TITLE: 'dsb.doc.info.title',
  CLOSE: 'dsb.doc.info.close',
  TITLE_LABEL: 'dsb.doc.info.field.title',
  SLUG_LABEL: 'dsb.doc.info.field.slug',
  DOCUMENT_ID_LABEL: 'dsb.doc.info.field.document_id',
  WORD_COUNT_LABEL: 'dsb.doc.info.field.word_count',
  STAGE_LABEL: 'dsb.doc.info.field.stage',
  STAGE_PUBLISHED: 'dsb.doc.info.stage.published',
  STAGE_UNPUBLISHED: 'dsb.doc.info.stage.unpublished',
  CREATION_DATE_LABEL: 'dsb.doc.info.field.creation_date',
  CREATED_BY_LABEL: 'dsb.doc.info.field.created_by',
  LAST_MODIFIED_LABEL: 'dsb.doc.info.field.last_modified',
  LAST_MODIFIED_BY_LABEL: 'dsb.doc.info.field.last_modified_by',
} as const satisfies Record<string, TTransKey>

export const DOC_INFO_EMPTY = '-'
