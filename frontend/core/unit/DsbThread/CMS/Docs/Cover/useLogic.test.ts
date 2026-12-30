import { act, renderHook } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'

import type { TDocCoverPinnedDocAppearance } from '~/unit/DocCovers/spec'

import DashboardSchema from '../../../schema/docs'
import useLogic from './useLogic'

const mocks = vi.hoisted(() => ({
  cover: null as unknown,
  mutate: vi.fn(),
  reload: vi.fn(),
}))

vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'user:owner' }) }))
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: mocks.mutate }))

vi.mock('@tanstack/react-query', async () => ({
  ...(await vi.importActual('@tanstack/react-query')),
  useQuery: () => ({ data: { docCover: mocks.cover }, refetch: mocks.reload }),
}))

vi.mock('~/stores/community/hooks', () => ({
  default: () => ({ slug: 'home' }),
}))
vi.mock('~/stores/dsbShell/hooks', () => ({
  default: () => ({ docCoverLayout: 'OUTLINE_COLUMNS' }),
}))

describe('docs cover appearance', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    mocks.cover = null
    mocks.mutate.mockResolvedValue(undefined)
  })

  it('scopes dashboard cards and pins to the selected collection and normalizes GraphQL nodes', () => {
    mocks.cover = {
      cards: [
        {
          items: [
            { type: 'GROUP', leafCount: 3, href: '/home/doc/editor?docId=1#intro' },
            { type: 'PAGE', docId: '1', href: '/home/doc/editor?docId=1' },
            { type: 'LINK', href: 'https://example.org/doc' },
          ],
        },
      ],
      pinnedDocs: [{ href: '/home/doc?node=stable#read', doc: { title: 'Pinned' } }],
    }
    const { result } = renderHook(() => useLogic('collection-a', 'cloud'))
    expect(result.current.data.cards[0].items).toMatchObject([
      { type: 'group', leafCount: 3, href: '/home/doc/editor?docId=1&collection=cloud#intro' },
      { type: 'page', href: '/home/doc/editor?docId=1&collection=cloud' },
      { type: 'link', href: 'https://example.org/doc' },
    ])
    expect(result.current.data.pinnedDocs[0].href).toBe(
      '/home/doc?node=stable&collection=cloud#read',
    )
  })

  it('serializes appearance for the Json scalar mutation variable', async () => {
    const appearance: TDocCoverPinnedDocAppearance = { dark: {}, light: {} }
    const { result } = renderHook(() => useLogic('collection-a', 'cloud'))

    await act(() => result.current.updateAppearance('node-1', appearance))

    expect(mocks.mutate).toHaveBeenCalledWith(DashboardSchema.updatePinnedDocAppearance, {
      appearance: JSON.stringify(appearance),
      commandId: expect.stringMatching(
        /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i,
      ),
      community: 'home',
      collectionId: 'collection-a',
      nodeId: 'node-1',
    })
    expect(mocks.reload).toHaveBeenCalledOnce()
  })
})
