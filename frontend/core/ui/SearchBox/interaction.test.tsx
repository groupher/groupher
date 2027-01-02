import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { fireEvent, render, screen } from '@testing-library/react'
import { renderToString } from 'react-dom/server'
import { beforeEach, expect, it, vi } from 'vitest'

import SearchBox from './index'

const { identity, request } = vi.hoisted(() => ({
  identity: { accountScope: null as string | null, ref: 'cm_ref' },
  request: vi.fn(),
}))
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: request }))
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

beforeEach(() => {
  identity.accountScope = null
  identity.ref = 'cm_ref'
  request.mockReset()
})

it('keeps the SSR trigger disabled and searches the current community after hydration', () => {
  identity.accountScope = 'user:reader'
  expect(renderToString(<SearchBox />)).toContain('disabled=""')
  const client = new QueryClient()
  render(
    <QueryClientProvider client={client}>
      <SearchBox />
    </QueryClientProvider>,
  )
  const trigger = screen.getByTestId('search-box')
  expect(trigger).toBeEnabled()
  fireEvent.click(trigger)
  const input = screen.getByRole('searchbox')
  expect(input).toBeVisible()
  request.mockImplementationOnce(() => new Promise(() => {}))
  fireEvent.change(input, { target: { value: 'Docker' } })
  fireEvent.click(screen.getByRole('button', { name: '搜索' }))
  expect(request.mock.calls[0][1].communityRef).toBe('cm_ref')
  expect(request.mock.calls[0][2].accountScope).toBe('user:reader')
  client.clear()
})

it.each(['draft', 'submitted'])(
  'preserves the %s form on session resolution and clears it on scope changes',
  async (state) => {
    request.mockImplementationOnce(() => new Promise(() => {}))
    request.mockResolvedValueOnce({
      searchOwnedArticles: { entries: [], endCursor: null, hasNextPage: false },
    })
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
    if (state === 'submitted') {
      fireEvent.click(submit)
      expect(request).toHaveBeenCalledTimes(1)
    }
    identity.accountScope = 'user:reader'
    view.rerender(tree())
    if (state === 'submitted') {
      expect(request).toHaveBeenCalledTimes(2)
      expect(request.mock.calls[1][1].text).toBe('Docker')
      expect(request.mock.calls[1][2].accountScope).toBe('user:reader')
      expect(await screen.findByText('没有匹配的内容')).toBeVisible()
    }
    expect(screen.getByRole('dialog')).toBe(dialog)
    expect(screen.getByRole('button', { name: '搜索' })).toBe(submit)
    expect(screen.getByRole('searchbox')).toHaveValue('Docker')
    identity.accountScope = 'user:another'
    view.rerender(tree())
    expect(screen.getByRole('searchbox')).toHaveValue('')
    expect(screen.queryByText('没有匹配的内容')).toBeNull()
    expect(request).toHaveBeenCalledTimes(state === 'submitted' ? 2 : 0)
    fireEvent.change(input, { target: { value: 'other' } })
    identity.ref = 'cm_other'
    view.rerender(tree())
    expect(screen.getByRole('searchbox')).toHaveValue('')
    client.clear()
  },
)
