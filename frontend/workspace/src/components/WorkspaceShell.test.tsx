import { fireEvent, render, screen } from '@testing-library/react'
import type { ReactNode } from 'react'
import { expect, it, vi } from 'vitest'

import WorkspaceShell from './WorkspaceShell'

const state = vi.hoisted(() => ({ pathname: '/home/doc/import' }))
const Boundary = vi.hoisted(
  () =>
    ({ children }: { children: ReactNode }) =>
      children,
)

vi.mock('@tanstack/react-router', () => ({
  useLocation: ({ select }: { select: (location: typeof state) => boolean }) => select(state),
}))
vi.mock('@tanstack/react-query', () => ({ useSuspenseQuery: () => ({ data: {} }) }))
vi.mock('~/app/providers', () => ({ GlobalProvider: Boundary }))
vi.mock('~/query', () => ({ Q: { dsb: { slug: vi.fn() }, wallpaper: { slug: vi.fn() } } }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'owner' }) }))
vi.mock('~/stores/dsbShell/provider', () => ({ default: Boundary }))
vi.mock('~/stores/metric', () => ({ MetricProvider: Boundary }))
vi.mock('~/unit/CommunityDigest/DsbLayout', () => ({ default: () => null }))
vi.mock('~/unit/DsbThread', () => ({ SideMenu: () => <nav>Menu</nav> }))
vi.mock('~/unit/DsbThread/PendingSaveNotice', () => ({ default: () => null }))
vi.mock('~/unit/DsbThread/SideMenu/NavigationSession', () => ({ default: Boundary }))
vi.mock('./DsbProjectionProvider', () => ({ default: Boundary }))
vi.mock('./WallpaperEditorBoundary', () => ({ default: Boundary }))
vi.mock('./WorkspaceNavigationGuard', () => ({ default: () => null }))
vi.mock('./PlatformInsightsLink', () => ({ default: () => null }))

const shell = <WorkspaceShell data={{ community: 'home', demoMode: false }}>Review</WorkspaceShell>

it('keeps the import menu accessible on demand without changing other routes', () => {
  const view = render(shell)
  const toggle = screen.getByRole('button', { name: 'dsb.workspace.navigation' })
  const menu = screen.getByText('Menu').parentElement
  expect(toggle.getAttribute('aria-expanded')).toBe('false')
  expect(menu?.classList.contains('hidden')).toBe(true)
  expect(menu?.classList.contains('md:block')).toBe(true)
  fireEvent.click(toggle)
  expect(toggle.getAttribute('aria-expanded')).toBe('true')
  expect(menu?.classList.contains('hidden')).toBe(false)
  expect(screen.getByText('Review')).toBeTruthy()
  state.pathname = '/home/doc/editor'
  view.rerender(
    <WorkspaceShell data={{ community: 'home', demoMode: false }}>Review</WorkspaceShell>,
  )
  expect(screen.queryByRole('button')).toBeNull()
  expect(menu?.classList.contains('hidden')).toBe(false)
})
