export type TBeforeDashboardBack = () => Promise<boolean>

type EditGuard = {
  dirty: () => boolean
  busy: () => boolean
  discard?: () => void
}

const cleanupHandlers = new Set<TBeforeDashboardBack>()
const editGuards = new Set<EditGuard>()

/** Registers the existing page cleanup for every Workspace navigation. */
export const registerBeforeDashboardBack = (handler: TBeforeDashboardBack): (() => void) => {
  cleanupHandlers.add(handler)
  return () => {
    cleanupHandlers.delete(handler)
  }
}

/** Registers a live editor's pending changes without creating a separate store. */
export const registerWorkspaceEdit = (guard: EditGuard): (() => void) => {
  editGuards.add(guard)
  return () => {
    editGuards.delete(guard)
  }
}

/** 查询当前页面是否需要卸载保护。 */
export const hasWorkspacePendingEdits = (): boolean =>
  [...editGuards].some((guard) => guard.dirty() || guard.busy())

/** Runs one confirmation before cleaning up the current page. */
export const runBeforeDashboardBack = async (
  confirmLeave: () => boolean = () => true,
): Promise<boolean> => {
  if ([...editGuards].some((guard) => guard.busy())) return false
  const dirty = [...editGuards].filter((guard) => guard.dirty())
  if (dirty.length && !confirmLeave()) return false
  for (const cleanup of cleanupHandlers) {
    if (!(await cleanup())) return false
  }
  for (const guard of dirty) guard.discard?.()
  return true
}
