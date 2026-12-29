/** 分类标读的操作编号只在当前标签页和账户内续用。 */
export const inboxOperationKey = (scope: string, stream: 'MENTION' | 'NOTIFICATION') =>
  JSON.stringify(['inbox', scope, stream])

/** 站内偏好变更只重试同一代次与目标值。 */
export const directOperationKey = (scope: string) => JSON.stringify(['inbox', scope, 'direct'])

/** 退出或切号时移除旧账号的续作记录。 */
export const clearInboxOperations = (scope: string | null) => {
  if (!scope) return
  try {
    sessionStorage.removeItem(directOperationKey(scope))
    sessionStorage.removeItem(inboxOperationKey(scope, 'MENTION'))
    sessionStorage.removeItem(inboxOperationKey(scope, 'NOTIFICATION'))
  } catch {
    // 浏览器禁用会话存储时，没有可恢复的操作。
  }
}
