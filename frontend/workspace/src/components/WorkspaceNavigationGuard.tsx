import { useBlocker } from '@tanstack/react-router'

import useTrans from '~/hooks/useTrans'
import type { TDsbEditableFieldKey } from '~/spec'
import useDsbShell, { useDsbShellStore } from '~/stores/dsbShell/hooks'
import {
  hasWorkspacePendingEdits,
  runBeforeDashboardBack,
} from '~/unit/DsbThread/SideMenu/beforeBack'
import useWorkspaceEditGuard from '~/unit/DsbThread/SideMenu/useWorkspaceEditGuard'

/** Routes, history and menu actions share the same editing protection. */
export default function WorkspaceNavigationGuard() {
  const { t } = useTrans()
  const { touchedFields } = useDsbShell()
  const store = useDsbShellStore()
  useWorkspaceEditGuard(Object.keys(touchedFields).length > 0, false, () =>
    store.rollback(Object.keys(store.touchedFields) as TDsbEditableFieldKey[]),
  )
  useBlocker({
    enableBeforeUnload: hasWorkspacePendingEdits,
    shouldBlockFn: async ({ current, next, action }) => {
      const samePage =
        current.pathname === next.pathname &&
        current.search.mode === next.search.mode &&
        current.search.collection === next.search.collection
      // Editor-owned replacements already check the document switch; history and links still protect drafts.
      const docChanged =
        current.pathname.endsWith('/doc/editor') &&
        current.search.docId !== next.search.docId &&
        action !== 'REPLACE'
      const jobChanged =
        current.pathname.endsWith('/doc/import') &&
        current.search.job !== undefined &&
        current.search.job !== next.search.job
      if (samePage && !docChanged && !jobChanged) return false
      return !(await runBeforeDashboardBack(() => {
        // oxlint-disable-next-line no-alert -- One confirmation for all active editor drafts.
        return window.confirm(t('dsb.workspace.unsaved_confirm'))
      }))
    },
  })
  return null
}
