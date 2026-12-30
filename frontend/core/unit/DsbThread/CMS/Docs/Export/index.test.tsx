import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'

import DocExport from './index'

vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/stores/account/hooks', () => ({
  default: () => ({ isLogin: true, accountScope: 'user:alice' }),
}))
vi.mock('~/stores/community/hooks', () => ({ default: () => ({ slug: 'home' }) }))
vi.mock('~/stores/dsbShell/hooks', () => ({ useDsbShellSession: () => ({ demoMode: false }) }))
vi.mock('~/ui/Buttons/Button', () => ({ default: 'button' }))
vi.mock('~/schemas/pages/doc', () => ({ docsCollections: {} }))
vi.mock('~/query', () => ({ graphqlQueryOptions: () => ({}) }))
vi.mock('./salon', () => ({ default: () => ({}) }))
vi.mock('@tanstack/react-query', () => ({
  useQuery: () => ({
    data: {
      docsCollections: { collections: [{ id: 'collection', slug: 'cloud', title: 'Cloud' }] },
    },
  }),
}))

const preview = {
  token: 'opaque',
  expiresAt: new Date(Date.now() + 600_000).toISOString(),
  scope: 'public',
  format: 'native',
  collectionCount: 1,
  pageCount: 4,
  contentCount: 3,
  assetCount: 2,
  dependencies: [],
  blockers: [],
  losses: [],
}

const click = (name: string) => fireEvent.click(screen.getByText(name))
const prepare = () => click('dsb.doc.export.prepare')
const download = () => screen.getByText('dsb.doc.export.download')
afterEach(() => vi.unstubAllGlobals())

it('requires an explicit destination and invalidates the token when the selection changes', async () => {
  const fetcher = vi.fn().mockResolvedValue(Response.json(preview))
  vi.stubGlobal('fetch', fetcher)
  render(<DocExport />)
  expect(screen.getByText('dsb.doc.export.prepare')).toBeDisabled()
  click('Cloud (cloud)')
  prepare()
  await screen.findByText('dsb.doc.export.download')
  expect(JSON.parse(fetcher.mock.calls[0]![1].body)).toEqual({
    community: 'home',
    collectionIds: ['collection'],
    scope: 'public',
    format: 'native',
    excludeExternal: false,
  })
  fireEvent.change(screen.getByLabelText('dsb.doc.export.scope'), { target: { value: 'draft' } })
  expect(screen.queryByText('dsb.doc.export.download')).toBeNull()
})

it('blocks external dependencies until explicit exclusion and requires loss confirmation', async () => {
  const dependencies = [{ code: 'external_dependency', count: 2 }]
  const fetcher = vi
    .fn()
    .mockResolvedValueOnce(
      Response.json({ ...preview, dependencies, blockers: dependencies, token: null }),
    )
    .mockResolvedValueOnce(
      Response.json({
        ...preview,
        dependencies,
        losses: [{ code: 'external_excluded', count: 2 }],
      }),
    )
    .mockResolvedValueOnce(Response.json({ errorCode: 'export_forbidden' }, { status: 403 }))
  vi.stubGlobal('fetch', fetcher)
  render(<DocExport />)
  click('Cloud (cloud)')
  prepare()
  await screen.findByText('dsb.doc.export.blockers')
  expect(screen.queryByText('dsb.doc.export.download')).toBeNull()
  click('dsb.doc.export.external')
  prepare()
  await screen.findByText('dsb.doc.export.losses')
  expect(download()).toBeDisabled()
  click('dsb.doc.export.confirm')
  fireEvent.click(download())
  await screen.findByText('dsb.doc.export.forbidden')
  expect(screen.queryByText('dsb.doc.export.download')).toBeNull()
  expect(fetcher.mock.calls[2]![0]).toBe('/api/docs/export/download')
  expect(JSON.parse(fetcher.mock.calls[2]![1].body)).toEqual({ community: 'home', token: 'opaque' })
})

it('discards an expired token before download', async () => {
  const fetcher = vi
    .fn()
    .mockResolvedValue(Response.json({ ...preview, expiresAt: '2000-01-01T00:00:00Z' }))
  vi.stubGlobal('fetch', fetcher)
  render(<DocExport />)
  click('Cloud (cloud)')
  prepare()
  await waitFor(() => expect(screen.getByRole('alert')).toHaveTextContent('dsb.doc.export.expired'))
  expect(screen.queryByText('dsb.doc.export.download')).toBeNull()
})
