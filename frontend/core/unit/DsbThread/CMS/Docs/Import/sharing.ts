import type { TImportDecision, TImportOperation, TImportPlan } from './spec'

/** 按稳定正文键归组需要明确共享关系的页面，排除跳过、撤下及身份未解析的操作。 */
export function sharedPages(plan: TImportPlan) {
  const keys = new Set(
    plan.conflicts
      .filter((issue) => issue.code === 'sharedIdentity')
      .map((issue) => issue.contentKey),
  )
  for (const item of plan.decisions) {
    if (item.contentKey && (item.action === 'share' || item.action === 'independentCopy'))
      keys.add(item.contentKey)
  }
  const groups = new Map<string, TImportOperation[]>()
  for (const row of plan.operations) {
    if (
      !row.contentKey ||
      !keys.has(row.contentKey) ||
      row.nodeType !== 'page' ||
      row.decision === 'skip' ||
      row.operation === 'removalCandidate'
    )
      continue
    const pages = groups.get(row.contentKey) ?? []
    pages.push(row)
    groups.set(row.contentKey, pages)
  }
  for (const [key, pages] of groups) {
    const blocked = plan.conflicts.some(
      (issue) =>
        issue.contentKey === key &&
        (issue.code === 'unresolvedIdentity' || issue.resolution === 'skip'),
    )
    if (new Set(pages.map((row) => row.targetKey)).size < 2 || blocked) {
      groups.delete(key)
    }
  }
  return groups
}

/** 同一正文的所有目标一致选择共享或独立副本时返回该决定，缺少选择或选择不一致时返回空字符串。 */
export function sharedChoice(
  contentKey: string,
  pages: TImportOperation[],
  decisions: TImportDecision[],
) {
  const actions = pages.map(
    ({ targetKey }) =>
      decisions.find((item) => item.targetKey === targetKey && item.contentKey === contentKey)
        ?.action,
  )
  const action = actions[0]
  return (action === 'share' || action === 'independentCopy') &&
    actions.every((item) => item === action)
    ? action
    : ''
}
