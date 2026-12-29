import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { fireEvent, render, screen } from '@testing-library/react'
import { expect, it, vi } from 'vitest'

import SearchBox from './index'

const identity = vi.hoisted(() => ({ accountScope: null as string | null, ref: 'cm_ref' }))
vi.mock('~/stores/account/hooks', () => ({ default: () => identity }))
vi.mock('~/stores/community/hooks', () => ({ default: () => identity }))
vi.mock('@groupher/icons/site', () => ({ MagnifyingGlass: () => null, Close: () => null }))
vi.mock('~/hooks/useTheme', () => ({ default: () => ({ theme: 'light' }) }))
vi.mock('~/hooks/useTopGlow', () => ({ default: () => ({ glowType: 'none' }) }))
vi.mock('~/hooks/useShortcut', () => ({ default: vi.fn() }))
vi.mock('~/dom', () => ({ toggleGlobalBlur: vi.fn(), lockPage: vi.fn(), unlockPage: vi.fn() }))
vi.mock('~/hooks/useTwBelt', () => ({
  default: () => ({
    cn: (...args: string[]) => args.join(' '),
    fg: () => '',
    bg: () => '',
    br: () => '',
    fill: () => '',
    zIndex: () => '',
    hover: () => '',
    shadow: () => '',
    margin: () => '',
  }),
}))
vi.mock('~/ui/ViewportTracker', () => ({ default: () => null }))
vi.mock('~/platform/Link', () => ({ default: () => null }))

it('keeps the form and typed text while the signed-in session resolves', () => {
  const client = new QueryClient()
  const tree = () => (
    <QueryClientProvider client={client}>
      <SearchBox />
    </QueryClientProvider>
  )
  const view = render(tree())
  fireEvent.click(screen.getByTestId('search-box'))
  const dialog = screen.getByRole('dialog')
  const input = screen.getByRole('searchbox')
  fireEvent.change(input, { target: { value: 'Docker' } })
  const submit = screen.getByRole('button', { name: '搜索' })
  expect(submit).toBeEnabled()
  view.rerender(tree())
  expect(screen.getByRole('searchbox')).toBe(input)
  identity.accountScope = 'user:reader'
  view.rerender(tree())
  expect(screen.getByRole('dialog')).toBe(dialog)
  expect(screen.getByRole('button', { name: '搜索' })).toBe(submit)
  expect(screen.getByRole('searchbox')).toHaveValue('Docker')
  identity.accountScope = 'user:another'
  view.rerender(tree())
  expect(screen.getByRole('searchbox')).toHaveValue('')
  fireEvent.change(input, { target: { value: 'other' } })
  identity.ref = 'cm_other'
  view.rerender(tree())
  expect(screen.getByRole('searchbox')).toHaveValue('')
  client.clear()
})
