import { GROUPHER_AUTH_TOKEN_COOKIE } from '@groupher/contracts/auth'
import { afterEach, expect, it, vi } from 'vitest'

import {
  loadBlog,
  loadChangelog,
  loadTicket,
  loadArticleStats,
  loadPostTicketProgress,
  loadCommunity,
  refreshCommunity,
  loadPosts,
  loadPost,
  loadDoc,
  loadDocCollections,
  loadDocNode,
  loadDocTree,
} from './community'

const state = vi.hoisted(() => ({ cookie: '', headers: new Headers() }))
vi.mock('@tanstack/react-start', () => ({
  createServerFn: () => ({
    validator: () => ({ handler: (fn: unknown) => fn }),
    handler: (fn: unknown) => fn,
  }),
}))
vi.mock('@tanstack/react-start/server', () => ({
  getRequest: () =>
    new Request('https://community.example/home/post', { headers: { cookie: state.cookie } }),
  getResponseHeader: (name: string) => state.headers.get(name),
  setResponseHeader: (name: string, value: string) => state.headers.set(name, value),
}))
afterEach(() => {
  vi.unstubAllGlobals()
  state.headers = new Headers()
  state.cookie = ''
})

it.each(['owner', 'member'])('社区与帖子读取沿用 %s 的请求身份', async (identity) => {
  state.cookie = GROUPHER_AUTH_TOKEN_COOKIE + '=' + identity
  const request = vi.fn(
    async (_url: string, _init: { headers: { cookie: string }; body: string }) =>
      Response.json({
        data: {
          community: { slug: 'home' },
          postPage: { entries: [] },
          post: { innerId: '23' },
        },
      }),
  )
  vi.stubGlobal('fetch', request)
  const data = { community: 'home', innerId: '23' }
  await loadCommunity({ data })
  await refreshCommunity({ data })
  await loadPosts({ data })
  await loadPost({ data })
  expect(request).toHaveBeenCalledTimes(4)
  for (const [, init] of request.mock.calls) {
    expect(init.headers.cookie).toBe(state.cookie)
  }
  expect(JSON.parse(request.mock.calls[0][1].body).variables.userHasLogin).toBe(true)
  expect(state.headers.get('cache-control')).toBe('private, no-store')
})

it('登录时公开 Blog 和 Changelog 仍按匿名身份读取', async () => {
  state.cookie = GROUPHER_AUTH_TOKEN_COOKIE + '=member'
  const request = vi.fn(async (_url: string, _init: { headers: { cookie?: string } }) =>
    Response.json({ data: { blog: null, changelog: null } }),
  )
  vi.stubGlobal('fetch', request)
  const data = { community: 'home', innerId: '23' }
  await loadBlog({ data })
  await loadChangelog({ data })
  expect(request).toHaveBeenCalledTimes(2)
  for (const [, init] of request.mock.calls) expect(init.headers.cookie).toBeUndefined()
  expect(state.headers.get('cache-control')).toContain('public')
})

it('匿名公开引导保留缓存并按 Cookie 区分', async () => {
  vi.stubGlobal('fetch', async () => Response.json({ data: { community: { slug: 'home' } } }))
  await loadCommunity({ data: { community: 'home' } })
  expect(state.headers.get('cache-control')).toContain('public')
  expect(state.headers.get('vary')).toContain('Cookie')
})

it.each(['', 'revoked'])('拒绝结果不缓存 %s', async (identity) => {
  state.cookie = identity ? GROUPHER_AUTH_TOKEN_COOKIE + '=' + identity : ''
  vi.stubGlobal('fetch', async () =>
    Response.json({ data: { community: null }, errors: [{ extensions: { code: 5504 } }] }),
  )
  expect(await loadCommunity({ data: { community: 'home' } })).toBeNull()
  expect(state.headers.get('cache-control')).toBe('private, no-store')
})

it('私有社区的集合和节点随当前成员读取，匿名与撤权请求不能复用结果', async () => {
  const collection = { id: 'docs-id', slug: 'desktop', title: 'Desktop' }
  const page = {
    id: 'setup',
    type: 'PAGE',
    docId: 'article',
    href: '/home/doc/23/setup',
    unlisted: true,
  }
  const request = vi.fn(async (_url: string, init: { headers: { cookie?: string } }) => {
    if (init.headers.cookie !== GROUPHER_AUTH_TOKEN_COOKIE + '=member') {
      return Response.json({ data: null, errors: [{ extensions: { code: 5504 } }] })
    }
    return Response.json({
      data: {
        docPublicTree: { tabs: [] },
        docsCollections: { defaultCollectionId: collection.id, collections: [collection] },
        docPublicNode: page,
      },
    })
  })
  vi.stubGlobal('fetch', request)
  const data = { community: 'home' }
  const locator = { ...data, collectionId: collection.id, nodeId: page.id }
  for (const identity of ['member', '', 'revoked']) {
    state.cookie = identity ? GROUPHER_AUTH_TOKEN_COOKIE + '=' + identity : ''
    state.headers = new Headers()
    const result = await loadDocCollections({ data })
    expect(result?.collections ?? null).toEqual(identity === 'member' ? [collection] : null)
    expect(state.headers.get('cache-control')).toBe('private, no-store')
    expect(await loadDocNode({ data: locator })).toEqual(identity === 'member' ? page : null)
    expect(await loadDocTree({ data: { ...data, collectionId: collection.id } })).toEqual(
      identity === 'member' ? { tabs: [] } : null,
    )
    expect(state.headers.get('cache-control')).toBe('private, no-store')
  }
  expect(request.mock.calls.map(([, init]) => init.headers.cookie)).toEqual([
    ...Array(3).fill(GROUPHER_AUTH_TOKEN_COOKIE + '=member'),
    ...Array(3).fill(undefined),
    ...Array(3).fill(GROUPHER_AUTH_TOKEN_COOKIE + '=revoked'),
  ])
})

it('读取集合列表后按稳定集合 ID 请求公开树', async () => {
  const collection = { id: 'docs-id', slug: 'desktop', title: 'Desktop' }
  const request = vi.fn(async (_url: string, _init: { body: string }) =>
    Response.json({ data: { docPublicTree: { tabs: [] } } }),
  )
  request.mockResolvedValueOnce(
    Response.json({
      data: { docsCollections: { defaultCollectionId: collection.id, collections: [collection] } },
    }),
  )
  vi.stubGlobal('fetch', request)
  const data = { community: 'home' }
  const result = await loadDocCollections({ data })
  expect(result?.collections).toEqual([collection])
  expect(state.headers.get('cache-control')).toBe('no-store')
  await loadDocTree({ data: { ...data, collectionId: collection.id } })
  expect(state.headers.get('cache-control')).toBe('no-store')
  expect(JSON.parse(request.mock.calls[0][1].body).variables).toEqual(data)
  expect(JSON.parse(request.mock.calls[1][1].body).variables).toEqual({
    community: 'home',
    collectionId: collection.id,
  })
})

it('未列出页按稳定节点和集合单独读取，拒绝结果禁止缓存', async () => {
  const page = {
    id: 'setup',
    type: 'PAGE',
    docId: 'article',
    href: '/home/doc/23/setup',
    unlisted: true,
  }
  const request = vi.fn(async (_url: string, _init: { body: string }) =>
    Response.json({ data: { docPublicNode: null } }),
  )
  request.mockResolvedValueOnce(Response.json({ data: { docPublicNode: page } }))
  vi.stubGlobal('fetch', request)
  const data = { community: 'home', collectionId: 'cloud', nodeId: 'setup' }
  expect(await loadDocNode({ data })).toEqual(page)
  expect(JSON.parse(request.mock.calls[0][1].body).variables).toEqual(data)
  expect(state.headers.get('cache-control')).toBe('private, no-store')
  expect(await loadDocNode({ data: { ...data, collectionId: 'desktop' } })).toBeNull()
  expect(state.headers.get('cache-control')).toBe('private, no-store')
})

it('公开 Docs 直达读取保留标签并禁止复用解绑前的正文', async () => {
  vi.stubGlobal('fetch', async () => Response.json({ data: { doc: { innerId: '23' } } }))
  expect(await loadDoc({ data: { community: 'home', innerId: '23' } })).toEqual({ innerId: '23' })
  expect(state.headers.get('cache-control')).toBe('no-store')
  expect(state.headers.get('cache-tag')).toContain('community[home]')
})

it('私有正文使用成员身份，公开查询即使带 Cookie 也只读取匿名投影', async () => {
  state.cookie = GROUPHER_AUTH_TOKEN_COOKIE + '=member'
  const request = vi.fn(async (_url: string, _init: { headers: { cookie?: string } }) =>
    Response.json({ data: { docPublicTree: null }, errors: [{ extensions: { code: 5504 } }] }),
  )
  request.mockResolvedValueOnce(Response.json({ data: { doc: { innerId: '23' } } }))
  vi.stubGlobal('fetch', request)
  const data = { community: 'home', innerId: '23' }
  expect(await loadDoc({ data })).toEqual({ innerId: '23' })
  expect(
    await loadDocTree({
      data: { community: data.community, collectionId: 'docs-id', anonymous: true },
    }),
  ).toBeNull()
  request.mockResolvedValueOnce(
    Response.json({ data: { doc: null }, errors: [{ extensions: { code: 6008 } }] }),
  )
  expect(await loadDoc({ data: { ...data, anonymous: true } })).toBeNull()
  expect(request.mock.calls[0][1].headers.cookie).toBe(state.cookie)
  expect(request.mock.calls[1][1].headers.cookie).toBeUndefined()
  expect(request.mock.calls[2][1].headers.cookie).toBeUndefined()
  expect(state.headers.get('cache-control')).toBe('private, no-store')
})

it('撤权后正文拒绝且不缓存', async () => {
  state.cookie = GROUPHER_AUTH_TOKEN_COOKIE + '=revoked'
  vi.stubGlobal('fetch', async () =>
    Response.json({ data: { doc: null }, errors: [{ extensions: { code: 6008 } }] }),
  )
  expect(await loadDoc({ data: { community: 'home', innerId: '23' } })).toBeNull()
  expect(state.headers.get('cache-control')).toBe('private, no-store')
})

it('私有列表统计与进展使用成员凭据，拒绝结果不能转为空批次', async () => {
  state.cookie = GROUPHER_AUTH_TOKEN_COOKIE + '=member'
  const request = vi.fn(async (_url: string, _init: { headers: { cookie?: string } }) =>
    Response.json({ data: { postTicketProgress: [] } }),
  )
  request.mockResolvedValueOnce(
    Response.json({ data: null, errors: [{ extensions: { code: 5504 } }] }),
  )
  vi.stubGlobal('fetch', request)
  await expect(
    loadArticleStats({ data: { community: 'home', thread: 'POST', innerIds: ['23'] } }),
  ).rejects.toMatchObject({ errors: [{ extensions: { code: 5504 } }] })
  expect(await loadPostTicketProgress({ data: { community: 'home', postInnerIds: [23] } })).toEqual(
    [],
  )
  expect(request.mock.calls[0][1].headers.cookie).toBe(state.cookie)
  expect(request.mock.calls[1][1].headers.cookie).toBe(state.cookie)
  expect(state.headers.get('cache-control')).toBe('private, no-store')
})

it('工单详情使用本人凭据且只保留公开进展', async () => {
  state.cookie = GROUPHER_AUTH_TOKEN_COOKIE + '=member'
  const request = vi.fn(async (_url: string, _init: { headers: { cookie?: string } }) =>
    Response.json({
      data: {
        ticket: {
          innerId: 23,
          activity: { entries: [{ payload: 'internal' }] },
          updates: [
            { visibility: 'PUBLIC', body: 'visible' },
            { visibility: 'INTERNAL', body: 'internal' },
          ],
        },
      },
    }),
  )
  vi.stubGlobal('fetch', request)
  const data = { community: 'home', innerId: 23 }
  expect(await loadTicket({ data })).toEqual({
    innerId: 23,
    activity: null,
    updates: [{ visibility: 'PUBLIC', body: 'visible' }],
  })
  expect(request.mock.calls[0][1].headers.cookie).toBe(state.cookie)
  expect(state.headers.get('cache-control')).toBe('private, no-store')
  state.cookie = ''
  request.mockResolvedValueOnce(
    Response.json({ data: { ticket: null }, errors: [{ extensions: { code: 6301 } }] }),
  )
  expect(await loadTicket({ data })).toBeNull()
  expect(request.mock.calls[1][1].headers.cookie).toBeUndefined()
})

it('登录凭据不能进入匿名统计 hydration', async () => {
  state.cookie = GROUPHER_AUTH_TOKEN_COOKIE + '=member'
  const request = vi.fn()
  vi.stubGlobal('fetch', request)
  await expect(
    loadArticleStats({
      data: {
        community: 'home',
        thread: 'POST',
        innerIds: ['23'],
        anonymous: true,
      },
    }),
  ).rejects.toThrow('Article statistics session changed')
  expect(request).not.toHaveBeenCalled()
  expect(state.headers.get('cache-control')).toBe('private, no-store')
})
