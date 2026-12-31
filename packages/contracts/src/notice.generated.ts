// Generated from notice.json by scripts/generate-notice-contract.mjs. Do not edit directly.
export const NOTICE_CONTRACT_VERSION = 1 as const
export const NOTICE_ACTIVITY_TYPES = [
  'upvote',
  'comment',
  'reply',
  'collect',
  'follow',
  'ticket_status',
  'ticket_update',
  'ticket_visibility',
  'article_published',
] as const
export const NOTICE_REQUEST_TYPES = ['article_co_author', 'community_admin'] as const
export const NOTICE_REQUEST_ACTIONS = ['invite', 'apply', 'result'] as const
export const NOTICE_REQUEST_EVENTS = ['created', 'decided', 'cancelled', 'expired'] as const
export type NoticeActivityType = (typeof NOTICE_ACTIVITY_TYPES)[number]
export type NoticeRequestType = (typeof NOTICE_REQUEST_TYPES)[number]
export type NoticeRequestAction = (typeof NOTICE_REQUEST_ACTIONS)[number]
export type NoticeRequestEvent = (typeof NOTICE_REQUEST_EVENTS)[number]
