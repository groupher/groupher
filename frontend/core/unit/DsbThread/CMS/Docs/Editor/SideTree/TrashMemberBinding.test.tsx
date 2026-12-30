import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import type { ReactNode } from 'react'
import { expect, it, vi } from 'vitest'

import { docsCollections, docPublicTree } from '~/schemas/pages/doc'
import S from '~/unit/DsbThread/schema/docs'

import TrashMemberBinding from './TrashMemberBinding'

const { request } = vi.hoisted(() => ({ request: vi.fn() }))
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: request }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'user:owner' }) }))
vi.mock('~/ui/Modal', () => ({ default: ({ children }: { children: ReactNode }) => children }))
vi.mock('~/ui/Buttons', () => ({ Button: 'button' }))
vi.mock('./salon/mirror_page', () => ({ default: () => ({}) }))
vi.mock('~/unit/DsbThread/schema/docs', () => ({ default: { unbindDocsPage: 'unbind' } }))

const member = {
  id: 'trash-entry',
  articleId: 'article',
  bindingInstanceId: '9007199254740993',
  bindingActive: true,
  canUnbind: true,
  deletionStatus: 'EFFECTIVE' as const,
  removedFromPublic: true,
}

function mount(item = member) {
  const onUnbound = vi.fn()
  render(
    <QueryClientProvider client={new QueryClient()}>
      <TrashMemberBinding
        member={item}
        community='home'
        collectionId='target'
        onUnbound={onUnbound}
      />
    </QueryClientProvider>,
  )
  return onUnbound
}

it('shows a closed binding only as history', () => {
  mount({ ...member, bindingActive: false })
  expect(screen.getByText(/dsb.doc.unbind.history/)).toBeInTheDocument()
  expect(screen.queryByRole('button')).toBeNull()
  expect(request).not.toHaveBeenCalled()
})

it('disables unbinding when the server reports local references or missing target permissions', () => {
  mount({ ...member, canUnbind: false })
  expect(screen.getByRole('button', { name: 'dsb.doc.unbind.open' })).toBeDisabled()
  expect(request).not.toHaveBeenCalled()
})

it('keeps the binding on cancel and sends the original instance only after verifying another public position', async () => {
  request.mockImplementation(async (document) => {
    if (document === docsCollections) {
      return { docsCollections: { collections: [{ id: 'source', slug: 'guide', title: 'Guide' }] } }
    }
    if (document === docPublicTree) {
      return { docPublicTree: { tabs: [{ groups: [{ pages: [{ docId: 'article' }] }] }] } }
    }
    if (document === S.unbindDocsPage) return { unbindDocsPage: { done: true } }
    throw new Error('Unexpected operation')
  })
  const onUnbound = mount()
  const open = () => fireEvent.click(screen.getByRole('button', { name: 'dsb.doc.unbind.open' }))
  open()
  fireEvent.click(screen.getByRole('button', { name: 'dsb.doc.unbind.keep' }))
  expect(request).not.toHaveBeenCalled()
  open()
  const confirm = screen.getByRole('button', { name: 'dsb.doc.unbind.confirm' })
  expect(confirm).toBeDisabled()
  fireEvent.change(screen.getByLabelText('dsb.doc.unbind.source'), { target: { value: 'dev' } })
  fireEvent.click(screen.getByRole('button', { name: 'dsb.doc.unbind.collection' }))
  await screen.findByRole('option', { name: 'Guide (guide)' })
  fireEvent.change(screen.getByRole('combobox'), { target: { value: 'source' } })
  await waitFor(() => expect(confirm).toBeEnabled())
  fireEvent.click(confirm)
  await waitFor(() => expect(onUnbound).toHaveBeenCalledOnce())
  expect(request).toHaveBeenCalledWith(
    S.unbindDocsPage,
    {
      community: 'home',
      collectionId: 'target',
      articleId: member.articleId,
      bindingInstanceId: member.bindingInstanceId,
      sourceCommunity: 'dev',
      sourceCollectionId: 'source',
      commandId: expect.any(String),
    },
    { accountScope: 'user:owner' },
  )
})
