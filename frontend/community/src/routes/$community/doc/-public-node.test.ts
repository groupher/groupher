import { expect, it, vi } from 'vitest'

import { Route as Detail } from './$id/$slug'
import { Route as Index } from './index'
import { Route as Layout } from './route'

const loadDoc = vi.hoisted(() => vi.fn())
const loadDocNode = vi.hoisted(() => vi.fn())
const loadDocCollections = vi.hoisted(() => vi.fn())
const loadDocTree = vi.hoisted(() => vi.fn())
vi.mock('@community/server/community', () => ({
  loadDoc,
  loadDocNode,
  loadDocCollections,
  loadDocTree,
}))
vi.mock('@community/query/queries', () => ({
  communityQueries: { stat: vi.fn(), doc: vi.fn() },
  docTreeClientQuery: vi.fn(),
}))
vi.mock('@community/query/restrictedResource', () => ({
  loadResourceWithStatus: async (read: () => Promise<unknown>) => ({
    resource: await read(),
    restricted: null,
  }),
}))
vi.mock('~/unit/DocThread', () => ({ default: () => null }))
vi.mock('~/query/ArticleQueryProvider', () => ({ default: () => null }))
vi.mock('~/unit/ArticleView/ArticleFooter', () => ({ default: () => null }))
vi.mock('~/unit/CommunitySubscription/PostSubscription', () => ({ default: () => null }))
vi.mock('@community/components/RestrictedResource', () => ({ default: () => null }))

const page = {
  id: 'setup',
  docId: 'article',
  type: 'PAGE',
  unlisted: true,
  href: '/home/doc/23/setup',
}
const input = {
  context: {
    docPublicTree: { tabs: [] },
    docCollection: { selected: { id: 'cloud-id' } },
    queryClient: { ensureQueryData: vi.fn(), fetchQuery: vi.fn(async () => ({ id: 'article' })) },
    requestContext: { customDomain: false, hasSession: false },
  },
  deps: { node: 'setup', collection: 'cloud' },
  params: { community: 'home', id: '23', slug: 'setup' },
  location: { hash: 'steps' },
}
type Loader = (args: typeof input) => Promise<unknown>
const index = Index.options.loader as unknown as Loader
const detail = Detail.options.loader as unknown as Loader

it('keeps the unlisted node and anchor across the public redirect and detail authorization', async () => {
  loadDocNode.mockResolvedValue(page)
  await expect(index(input)).rejects.toMatchObject({
    options: { href: '/home/doc/23/setup?collection=cloud&node=setup#steps' },
  })
  await expect(detail(input)).resolves.toMatchObject({ doc: { id: 'article' } })
  expect(loadDocNode).toHaveBeenCalledWith({
    data: { community: 'home', collectionId: 'cloud-id', nodeId: 'setup' },
  })
})

it('rejects withdrawn nodes and mismatched article bindings', async () => {
  loadDocNode.mockResolvedValue(null)
  await expect(index(input)).rejects.toMatchObject({ isNotFound: true })
  loadDocNode.mockResolvedValue({ ...page, docId: 'other' })
  await expect(detail(input)).rejects.toMatchObject({ isNotFound: true })
})

const head = Detail.options.head as unknown as (args: {
  loaderData: { doc: { id: string }; restricted: null }
  params: typeof input.params
  matches: unknown[]
  match: { search: { collection?: string; node?: string } }
}) => { links: { rel: string; href: string }[] }

it('keeps the authorized node in the detail canonical on both public hosts', async () => {
  loadDocNode.mockResolvedValue(page)
  const loaderData = (await detail(input)) as { doc: { id: string }; restricted: null }
  const args = { loaderData, params: input.params, match: { search: input.deps } }
  expect(head({ ...args, matches: [] }).links).toEqual([
    { rel: 'canonical', href: '/home/doc/23/setup?collection=cloud&node=setup' },
  ])
  const matches = [{ loaderData: { requestContext: { customDomain: true } } }]
  const match = { search: { collection: 'cloud', node: 'setup&other=1' } }
  loadDocNode.mockResolvedValue({ ...page, id: match.search.node })
  const customData = (await detail({ ...input, deps: match.search })) as typeof loaderData
  expect(head({ ...args, loaderData: customData, matches, match }).links).toEqual([
    { rel: 'canonical', href: '/doc/23/setup?collection=cloud&node=setup%26other%3D1' },
  ])
  expect(head({ ...args, matches: [], match: { search: { collection: 'cloud' } } }).links).toEqual([
    { rel: 'canonical', href: '/home/doc/23/setup?collection=cloud' },
  ])
})

it('enters the selected collection only when the request can read its catalog', async () => {
  const beforeLoad = Layout.options.beforeLoad as unknown as (args: {
    params: { community: string }
    search: typeof input.deps
    context: {
      requestContext: { hasSession: boolean }
      queryClient: { fetchQuery: () => Promise<{ docPublicTree: { tabs: [] } }> }
    }
  }) => Promise<unknown>
  const fetchQuery = vi.fn(async () => ({ docPublicTree: { tabs: [] as [] } }))
  const args = {
    params: { community: 'home' },
    search: input.deps,
    context: { requestContext: { hasSession: true }, queryClient: { fetchQuery } },
  }
  const selected = { id: 'cloud-id', slug: 'cloud', title: 'Cloud' }
  loadDocCollections.mockResolvedValueOnce({ collections: [selected] }).mockResolvedValueOnce(null)
  loadDocTree.mockResolvedValueOnce({ tabs: [] })
  await expect(beforeLoad(args)).resolves.toMatchObject({ docCollection: { selected } })
  expect(loadDocTree).toHaveBeenCalledWith({
    data: { community: 'home', collectionId: 'cloud-id' },
  })
  expect(fetchQuery).not.toHaveBeenCalled()
  await expect(
    beforeLoad({ ...args, context: { ...args.context, requestContext: { hasSession: false } } }),
  ).rejects.toMatchObject({ isNotFound: true })
  loadDocCollections.mockResolvedValueOnce({ collections: [selected] })
  await beforeLoad({ ...args, context: { ...args.context, requestContext: { hasSession: false } } })
  expect(fetchQuery).toHaveBeenCalledTimes(1)
})

it('reads a member document without publishing its content to the anonymous query cache', async () => {
  const fetchQuery = vi.fn()
  loadDoc.mockResolvedValueOnce({ id: 'article' })
  loadDocNode.mockResolvedValueOnce(page)
  const context = {
    ...input.context,
    requestContext: { customDomain: false, hasSession: true },
    queryClient: { ...input.context.queryClient, fetchQuery },
  }
  await expect(detail({ ...input, context })).resolves.toMatchObject({ doc: { id: 'article' } })
  expect(loadDoc).toHaveBeenCalledWith({ data: { community: 'home', innerId: '23' } })
  expect(fetchQuery).not.toHaveBeenCalled()
})
