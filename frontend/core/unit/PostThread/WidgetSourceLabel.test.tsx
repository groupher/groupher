import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import { expect, it, vi } from 'vitest'

import { browserGraphQLRequest } from '~/graphql/client'

import WidgetSourceLabel from './WidgetSourceLabel'

vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: vi.fn() }))
vi.mock('~/stores/account/hooks', () => ({
  default: () => ({ accountScope: 'anonymous', loading: false }),
}))

it('loads a source excerpt on inspection and dismisses it with Escape', async () => {
  const client = new QueryClient()
  vi.mocked(browserGraphQLRequest).mockResolvedValue({
    post: {
      widgetSiteName: '示例商店',
      widgetAnnotationSummary: '价格显示重复',
      widgetEnvironment: {
        browser: 'chrome',
        os: 'linux',
        width: 1280,
        height: 900,
        appVersion: '2.4.1',
      },
    },
  })
  const view = render(
    <QueryClientProvider client={client}>
      <WidgetSourceLabel site='shop.example' community='home' innerId='17' />
    </QueryClientProvider>,
  )
  try {
    const button = screen.getByRole('button', { name: 'Widget' })
    expect(browserGraphQLRequest).not.toHaveBeenCalled()
    fireEvent.focus(button)
    await waitFor(() => expect(screen.getByRole('tooltip')).toHaveTextContent('价格显示重复'))
    expect(screen.getByRole('tooltip')).toHaveTextContent('chrome · linux · 1280 × 900 · 2.4.1')
    expect(screen.getByRole('tooltip')).toHaveTextContent('示例商店')
    expect(screen.getByRole('tooltip')).toHaveTextContent('shop.example')
    expect(vi.mocked(browserGraphQLRequest).mock.lastCall?.[1]).toEqual({
      article: { community: 'home', innerId: '17', thread: 'POST' },
      community: 'home',
    })
    fireEvent.keyDown(button, { key: 'Escape' })
    expect(screen.queryByRole('tooltip')).toBeNull()
  } finally {
    view.unmount()
    client.clear()
  }
})

it('looks up the nested reply by its own number and clears the previous reply detail', async () => {
  const client = new QueryClient()
  vi.mocked(browserGraphQLRequest)
    .mockResolvedValueOnce({
      oneComment: {
        widgetSite: 'checkout.example',
        widgetSiteName: '结账页',
        widgetEnvironment: { browser: 'firefox', os: 'linux', width: 1440, height: 900 },
      },
    })
    .mockResolvedValueOnce({ oneComment: { widgetSite: 'shop.example', widgetEnvironment: null } })
  const label = (commentInnerId: string) => (
    <QueryClientProvider client={client}>
      <WidgetSourceLabel community='home' innerId='17' commentInnerId={commentInnerId} />
    </QueryClientProvider>
  )
  const view = render(label('21'))
  try {
    fireEvent.focus(screen.getByRole('button', { name: 'Widget' }))
    await waitFor(() => expect(screen.getByRole('tooltip')).toHaveTextContent('checkout.example'))
    expect(screen.getByRole('tooltip')).toHaveTextContent('firefox · linux · 1440 × 900')
    expect(vi.mocked(browserGraphQLRequest).mock.lastCall?.[1]).toEqual({
      community: 'home',
      comment: { article: { community: 'home', innerId: '17', thread: 'POST' }, innerId: '21' },
    })
    view.rerender(label('22'))
    await waitFor(() => expect(screen.getByRole('tooltip')).toHaveTextContent('shop.example'))
    expect(screen.getByRole('tooltip')).not.toHaveTextContent('firefox')
  } finally {
    view.unmount()
    client.clear()
  }
})
