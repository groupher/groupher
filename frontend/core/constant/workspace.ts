/** Workspace 信息架构中的规划入口。 */
export const WORKSPACE_PERSONAL_ENTRIES = [
  { section: 'inbox', title: 'dsb.workspace.inbox' },
  { section: 'mentions', title: 'dsb.workspace.mentions' },
  { section: 'my-work', title: 'dsb.workspace.my_work' },
  { section: 'discussions', title: 'dsb.workspace.discussions' },
] as const

export const WORKSPACE_PLANNED_ENTRIES = [
  { section: 'customers', title: 'dsb.workspace.customers' },
  { section: 'feedback-insights', title: 'dsb.workspace.feedback_insights' },
  { section: 'ai-agent', title: 'dsb.workspace.ai_agent' },
  { section: 'automation', title: 'dsb.workspace.automation' },
] as const

/** 判断路径是否对应已登记的规划入口。 */
export const isPlannedWorkspacePath = (path: string): boolean =>
  [...WORKSPACE_PERSONAL_ENTRIES, ...WORKSPACE_PLANNED_ENTRIES].some(
    ({ section }) => section === path,
  )
