import {
  createMemoryHistory,
  createRootRoute,
  createRoute,
  createRouter,
  Outlet,
  RouterProvider,
  useBlocker,
} from '@tanstack/react-router'
import { act, render, screen, waitFor } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'

import { MENU_VIEW } from '../constant'
import { menuViewForPath, resolveReturnPath, updateReturnPaths } from './navigation'
import useConfirmedWorkspaceLocation, {
  useConfirmedWorkspaceRouteStatus,
} from './useConfirmedWorkspaceLocation'

vi.unmock('@tanstack/react-router')

function CurrentMenu() {
  const location = useConfirmedWorkspaceLocation()
  const routeStatus = useConfirmedWorkspaceRouteStatus()
  return (
    <>
      <output data-testid='view'>{menuViewForPath(location.pathname)}</output>
      <output data-testid='href'>{location.href}</output>
      <output data-testid='route-status'>{routeStatus}</output>
      <Outlet />
    </>
  )
}

function BlockedPost() {
  const blocker = useBlocker({ shouldBlockFn: () => true, withResolver: true })
  return blocker.status === 'blocked' ? (
    <button type='button' onClick={blocker.reset}>
      Cancel leaving
    </button>
  ) : null
}

function createTestRouter(initialEntry: string) {
  const root = createRootRoute({ component: CurrentMenu })
  const post = createRoute({
    getParentRoute: () => root,
    path: '/home/post/content',
    component: BlockedPost,
  })
  const settings = createRoute({
    getParentRoute: () => root,
    path: '/home/settings',
    component: () => null,
  })
  const monitor = createRoute({
    getParentRoute: () => root,
    path: '/home/monitoring/mcp',
    validateSearch: (search: Record<string, unknown>) => ({
      findingId: search.findingId,
      day: search.day,
    }),
    component: () => null,
  })
  return createRouter({
    routeTree: root.addChildren([post, settings, monitor]),
    history: createMemoryHistory({ initialEntries: [initialEntry] }),
  })
}

describe('confirmed Workspace location', () => {
  it('retains the active Post route when an editor cancels Settings navigation', async () => {
    const router = createTestRouter('/home/post/content?tab=latest#source')
    render(<RouterProvider router={router} />)
    await waitFor(() => expect(screen.getByTestId('route-status')).toHaveTextContent('valid'))
    expect(screen.getByTestId('view')).toHaveTextContent('post')
    await act(async () => {
      void router.navigate({ to: '/home/settings', resetScroll: false })
    })
    const cancel = await screen.findByRole('button', { name: 'Cancel leaving' })
    expect(screen.getByTestId('view')).toHaveTextContent('post')
    await act(async () => cancel.click())
    await waitFor(() => expect(screen.queryByRole('button', { name: 'Cancel leaving' })).toBeNull())
    expect(screen.getByTestId('href')).toHaveTextContent('/home/post/content?tab=latest#source')
    expect(router.history.location.pathname).toBe('/home/post/content')
  })

  it('returns through the real router to Monitor with its validated evidence query and fragment', async () => {
    const evidence = '/home/monitoring/mcp?findingId=123&day=2026-12-19#evidence'
    const router = createTestRouter(evidence)
    render(<RouterProvider router={router} />)
    await waitFor(() => expect(screen.getByTestId('href')).toHaveTextContent(evidence))
    await act(async () => router.navigate({ to: '/home/settings', resetScroll: false }))
    await waitFor(() => expect(screen.getByTestId('view')).toHaveTextContent('settings'))

    const returnPaths = updateReturnPaths(
      {},
      { href: evidence, view: MENU_VIEW.MAIN },
      { href: '/home/settings', view: MENU_VIEW.SETTINGS },
    )
    const back = resolveReturnPath(
      [returnPaths.settings ?? null],
      'home',
      MENU_VIEW.SETTINGS,
      () => true,
    )
    expect(back).toBe(evidence)
    await act(async () => router.navigate({ to: back as never, resetScroll: false }))
    await waitFor(() => expect(screen.getByTestId('href')).toHaveTextContent(evidence))
    expect(router.history.location.pathname).toBe('/home/monitoring/mcp')
    expect(router.history.location.search).toBe('?findingId=123&day=2026-12-19')
    expect(router.history.location.hash).toBe('#evidence')
  })

  it('marks an unmatched leaf as invalid instead of a return source', async () => {
    const router = createTestRouter('/home/post/nonexistent')
    render(<RouterProvider router={router} />)
    await waitFor(() =>
      expect(
        router.state.matches.some((route) => route._notFound || route.status === 'notFound'),
      ).toBe(true),
    )
  })
})
