import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { render, screen, waitFor } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'

import S from '~/unit/DsbThread/schema/docs'

import PublicMirrorNotice from './PublicMirrorNotice'

const mocks = vi.hoisted(() => ({ request: vi.fn() }))
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: mocks.request }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'user:1' }) }))
vi.mock('~/stores/community/hooks', () => ({ default: () => ({ slug: 'home' }) }))
vi.mock('../collection', () => ({ default: () => 'collection-a' }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))

describe('PublicMirrorNotice', () => {
  it('reads only the selected article and clears the label when switching to a pending mirror', async () => {
    mocks.request
      .mockResolvedValueOnce({ docsImpact: { public: true, articleIds: ['doc-a'] } })
      .mockResolvedValueOnce({
        docsImpact: { public: false, willBePublic: true, articleIds: ['doc-b'] },
      })
    const client = new QueryClient()
    const notice = (articleId: string) => (
      <QueryClientProvider client={client}>
        <PublicMirrorNotice articleId={articleId} />
      </QueryClientProvider>
    )

    const view = render(notice('doc-a'))
    const label = await screen.findByRole('status')
    expect(label).toHaveTextContent('dsb.doc.mirrored_public')
    expect(label).toHaveClass('text-red-500')
    expect(mocks.request).toHaveBeenCalledExactlyOnceWith(
      S.docsImpact,
      { community: 'home', collectionId: 'collection-a', articleIds: ['doc-a'] },
      expect.objectContaining({ accountScope: 'user:1' }),
    )

    view.rerender(notice('doc-b'))
    expect(screen.queryByRole('status')).not.toBeInTheDocument()
    await waitFor(() => expect(client.isFetching()).toBe(0))
    expect(mocks.request).toHaveBeenCalledTimes(2)
    expect(screen.queryByRole('status')).not.toBeInTheDocument()
  })
})
