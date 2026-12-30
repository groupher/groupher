import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import type { ReactNode } from 'react'
import { expect, it, vi } from 'vitest'

import { docsCollections, docPublicTree } from '~/schemas/pages/doc'
import S from '~/unit/DsbThread/schema/docs'

import { SIDE_TREE_NODE_TYPE } from './constant'
import MirrorPageModal from './MirrorPageModal'

const { request, reloadQueue } = vi.hoisted(() => ({ request: vi.fn(), reloadQueue: vi.fn() }))

vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: request }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ locale: 'zh', t: (key: string) => key }) }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'user:owner' }) }))
vi.mock('~/stores/community/hooks', () => ({ default: () => ({ slug: 'home' }) }))
vi.mock('../collection', () => ({ default: () => 'target' }))
vi.mock('../helper', () => ({ reloadDocsPublishQueue: reloadQueue }))
vi.mock('~/ui/Toaster', () => ({ toast: vi.fn() }))
vi.mock('~/ui/Modal', () => ({ default: ({ children }: { children: ReactNode }) => children }))
vi.mock('~/ui/Buttons', () => ({ Button: 'button' }))
vi.mock('./salon/mirror_page', () => ({ default: () => ({}) }))

async function openMirror(denied: boolean) {
  request.mockReset()
  reloadQueue.mockClear()
  request.mockImplementation(async (document, variables) => {
    if (document === docsCollections) {
      const collections =
        variables.community === 'home'
          ? [{ id: 'target', slug: 'cloud', title: 'Cloud' }]
          : [{ id: 'source', slug: 'guide', title: 'Guide' }]
      return { docsCollections: { collections } }
    }
    if (document === docPublicTree) {
      const page = { id: 'node', type: 'PAGE', docId: 'article', title: 'Install' }
      const group = { id: 'group', title: 'Setup', pages: [page] }
      return { docPublicTree: { tabs: [{ groups: [group] }] } }
    }
    if (document === S.mirrorDocsPage) {
      if (denied) throw new Error('permission_denied')
      return { mirrorDocsPage: { nodeId: 'new-node', articleId: 'article', treeRevision: 8 } }
    }
    throw new Error('Unexpected request')
  })
  const onCreated = vi.fn()
  const onClose = vi.fn()
  render(
    <QueryClientProvider
      client={new QueryClient({ defaultOptions: { queries: { retry: false } } })}
    >
      <MirrorPageModal
        group={{
          id: 'folder',
          parentNodeId: 'tab',
          type: SIDE_TREE_NODE_TYPE.GROUP,
          title: 'Start',
          pages: [],
        }}
        treeRevision={7}
        onClose={onClose}
        onCreated={onCreated}
      />
    </QueryClientProvider>,
  )
  await screen.findByText(/home \/ Cloud \/ Start/)
  fireEvent.change(screen.getByLabelText('来源社区标识'), { target: { value: 'dev' } })
  fireEvent.click(screen.getByRole('button', { name: '查找集合' }))
  await screen.findByRole('option', { name: 'Guide (guide)' })
  fireEvent.change(screen.getByLabelText('来源集合'), { target: { value: 'source' } })
  await screen.findByRole('option', { name: 'Setup / Install' })
  fireEvent.change(screen.getByLabelText('原文'), { target: { value: 'article' } })
  fireEvent.click(screen.getByRole('button', { name: '镜像现有页面' }))
  return { onCreated, onClose }
}

it('submits the selected source to the destination folder and refreshes the tree and queue', async () => {
  const { onCreated, onClose } = await openMirror(false)
  await waitFor(() => expect(onCreated).toHaveBeenCalledOnce())
  expect(request).toHaveBeenCalledWith(
    S.mirrorDocsPage,
    {
      community: 'home',
      collectionId: 'target',
      treeRevision: 7,
      parentNodeId: 'folder',
      articleId: 'article',
      sourceCommunity: 'dev',
      sourceCollectionId: 'source',
      commandId: expect.any(String),
    },
    { accountScope: 'user:owner' },
  )
  expect(reloadQueue).toHaveBeenCalledOnce()
  expect(onClose).toHaveBeenCalledOnce()
})

it('keeps the source selection and explains access failure without refreshing the directory', async () => {
  const { onCreated, onClose } = await openMirror(true)
  expect((await screen.findByRole('alert')).textContent).toContain('访问权限')
  expect((screen.getByLabelText('原文') as HTMLSelectElement).value).toBe('article')
  expect(onCreated).not.toHaveBeenCalled()
  expect(reloadQueue).not.toHaveBeenCalled()
  expect(onClose).not.toHaveBeenCalled()
})
