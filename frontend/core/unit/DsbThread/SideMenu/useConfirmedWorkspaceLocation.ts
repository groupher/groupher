'use client'

import { useRouterState } from '@tanstack/react-router'

/** 侧栏仅在路由完成导航后更新。 */
export default function useConfirmedWorkspaceLocation() {
  return useRouterState({ select: (state) => state.resolvedLocation ?? state.location })
}

/** 返回记录仅来自已完成且未发生错误或 Not Found 的实际路由。 */
export function useConfirmedWorkspaceRouteStatus(): 'pending' | 'valid' | 'invalid' {
  return useRouterState({
    select: (state) => {
      if (state.status === 'pending') return 'pending'
      return state.matches.length > 0 &&
        state.matches.every((match) => match.status === 'success' && !match._notFound)
        ? 'valid'
        : 'invalid'
    },
  })
}
