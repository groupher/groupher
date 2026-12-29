'use client'

import { createContext, type ReactNode, use, useCallback, useRef, useState } from 'react'

import type { MENU_VIEW, WorkspaceTab } from '../constant'
import type { ReturnPaths } from './navigation'

type NavigationSession = {
  activeTab: WorkspaceTab
  cmsCollapsed: boolean
  tabPaths: Partial<Record<WorkspaceTab, string>>
  folds: Record<string, boolean>
  returnPaths: ReturnPaths
}

const createSession = (): NavigationSession => ({
  activeTab: 'home',
  cmsCollapsed: false,
  tabPaths: {},
  folds: {},
  returnPaths: {},
})

function useSessionState() {
  const [session, setSession] = useState<NavigationSession>(createSession)
  const previousRef = useRef<{ href: string; view: MENU_VIEW } | null>(null)
  const scrollPositionsRef = useRef<Record<string, number>>({})
  const recordCmsRoute = useCallback((next: { href: string; view: MENU_VIEW }) => {
    const source = previousRef.current
    previousRef.current = next
    return source
  }, [])
  const getScrollPosition = useCallback((key: string) => scrollPositionsRef.current[key] ?? 0, [])
  const recordScrollPosition = useCallback((key: string, position: number) => {
    scrollPositionsRef.current[key] = position
  }, [])
  return { session, setSession, recordCmsRoute, getScrollPosition, recordScrollPosition }
}

const SessionContext = createContext<ReturnType<typeof useSessionState> | null>(null)

/** 读取当前社区 Shell 内的导航会话。 */
export function useNavigationSession() {
  const session = use(SessionContext)
  if (!session) throw new Error('Workspace navigation session is missing')
  return session
}

export default function NavigationSessionProvider({ children }: { children: ReactNode }) {
  const state = useSessionState()
  return <SessionContext.Provider value={state}>{children}</SessionContext.Provider>
}
