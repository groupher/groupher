import { fireEvent, render, screen, waitFor } from '@testing-library/react'

import Tooltip from './index'
const state = vi.hoisted(() => ({ theme: 'light' }))
vi.mock('~/hooks/useTheme', () => ({ default: () => ({ theme: state.theme }) }))
vi.mock('~/hooks/useOverlayDark', () => ({ default: () => false }))
vi.mock('./salon', () => ({
  default: () => ({ content: '', tooltip: '' }),
  cn: (...args: string[]) => args.join(' '),
}))
beforeEach(() => {
  state.theme = 'light'
  vi.stubGlobal(
    'ResizeObserver',
    class {
      observe() {}
      disconnect() {}
    },
  )
})
afterEach(() => vi.unstubAllGlobals())
it('keeps the React-owned menu instance usable after a theme change', async () => {
  const view = () => (
    <Tooltip accessibleContent trigger='click' content={<button>Log out</button>}>
      <button>Open account menu</button>
    </Tooltip>
  )
  const { rerender } = render(view())
  fireEvent.click(screen.getByRole('button', { name: 'Open account menu' }))
  await waitFor(() => expect(screen.getByRole('button', { name: 'Log out' })).toBeVisible())
  state.theme = 'dark'
  rerender(view())
  await waitFor(() =>
    expect(screen.queryByRole('button', { name: 'Log out' })).not.toBeInTheDocument(),
  )
  fireEvent.click(screen.getByRole('button', { name: 'Open account menu' }))
  await waitFor(() => expect(screen.getByRole('button', { name: 'Log out' })).toBeVisible())
})
