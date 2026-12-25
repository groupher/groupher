'use client'

import useGate from '~/hooks/useGate'
import {
  canAccessWorkspaceDemoPath,
  canAccessWorkspacePath,
  defaultWorkspacePath,
} from '~/hooks/useGate/workspace-access'
import useCommunity from '~/stores/community/hooks'
import { useDsbShellSession } from '~/stores/dsbShell/hooks'

/** 复用路由准入合同过滤 Workspace 菜单与封面，包括独立演示模式。 */
export default function useWorkspaceMenuAccess() {
  const { slug, ref } = useCommunity()
  const { demoMode } = useDsbShellSession()
  const gate = useGate({ community: { slug, ref: ref ?? '' } })
  const ready = demoMode || (!gate.loading && !gate.error)
  const canAccess = (path: string) =>
    ready &&
    (demoMode ? canAccessWorkspaceDemoPath(path) : canAccessWorkspacePath(path, slug, gate))
  const defaultPath = !ready ? undefined : demoMode ? 'overview' : defaultWorkspacePath(slug, gate)
  return { canAccess, defaultPath, ready }
}
