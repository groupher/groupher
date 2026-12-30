import { GATE_ACTION, type TGateAction } from '@groupher/contracts/gate'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { render, screen } from '@testing-library/react'
import { expect, it, vi } from 'vitest'

import DocCollectionSelect from './DocCollectionSelect'

const { can } = vi.hoisted(() => ({ can: vi.fn() }))

vi.mock('@tanstack/react-router', () => ({
  useLocation: () => ({ pathname: '/home/doc/editor' }),
  useNavigate: () => vi.fn(),
}))
vi.mock('~/hooks/useGate', () => ({ default: () => ({ isLogin: true, can }) }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/stores/community/hooks', () => ({ default: () => ({ slug: 'home', ref: 'home' }) }))
vi.mock('~/stores/dsbShell/hooks', () => ({ useDsbShellSession: () => ({ demoMode: false }) }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'user:alice' }) }))

const primary = { id: 'primary', slug: 'docs', title: 'Docs' }

function renderSelect(collections: (typeof primary)[]) {
  render(
    <QueryClientProvider client={new QueryClient()}>
      <DocCollectionSelect
        slug={primary.slug}
        collectionId={primary.id}
        defaultCollectionId={collections[collections.length - 1].id}
        collections={collections}
      />
    </QueryClientProvider>,
  )
}

it('allows switching but hides both management actions without queue configuration permission', () => {
  can.mockImplementation((action: TGateAction) => action === GATE_ACTION.DOC_QUEUE_WRITE)
  renderSelect([primary, { id: 'cloud', slug: 'cloud', title: 'Cloud' }])
  expect(screen.getByRole('combobox')).toBeTruthy()
  expect(screen.queryByRole('button')).toBeNull()
  expect(can).toHaveBeenCalledWith(GATE_ACTION.DOC_QUEUE_CONFIGURE, {
    scope: 'community',
    community: 'home',
  })
})

it('offers creation with a single collection to a queue configurator', () => {
  can.mockImplementation((action: TGateAction) => action === GATE_ACTION.DOC_QUEUE_CONFIGURE)
  renderSelect([primary])
  expect(screen.getByRole('button', { name: 'dsb.doc.collection.create' })).toBeTruthy()
})
