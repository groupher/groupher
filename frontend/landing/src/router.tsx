import { createRouter } from '@tanstack/react-router'

import NotFound from './NotFound'
import { routeTree } from './routeTree.gen'

/** Creates the Landing TanStack router. */
export function getRouter() {
  const options = {
    routeTree,
    scrollRestoration: true,
    trailingSlash: 'never',
    defaultNotFoundComponent: NotFound,
  }

  const router = createRouter(options as unknown as Parameters<typeof createRouter>[0])
  if (import.meta.env.VITE_GROUPHER_WIDGET_ID && typeof window !== 'undefined') {
    const host = window as Window & {
      GroupherWidget?: (command: 'update', context: { pageKey: string }) => void
    }
    router.subscribe('onResolved', ({ toLocation, pathChanged }) => {
      if (pathChanged) host.GroupherWidget?.('update', { pageKey: toLocation.pathname })
    })
  }
  return router
}

declare module '@tanstack/react-router' {
  interface Register {
    router: ReturnType<typeof getRouter>
  }
}
