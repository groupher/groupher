import { expect, it } from 'vitest'

import { collectionHref, hasDoc, publicNodePath, publicPagePath } from './helper'

it.each([
  ['Link', '/home/doc?collection=cloud&node=setup#install'],
  ['Pin', '/home/doc?collection=cloud&node=quick-start'],
  ['正文', '/home/doc/1/start?collection=old&tab=guide#intro'],
])('保留 %s 显式指定的目标集合', (_, href) => {
  expect(collectionHref(href, 'sdk')).toBe(href)
})

it('仅为未指定集合的站内文档链接补充当前集合', () => {
  expect(collectionHref('/home/doc/1/start?tab=guide#intro', 'sdk')).toBe(
    '/home/doc/1/start?tab=guide&collection=sdk#intro',
  )
  expect(collectionHref('/doc/1/start#intro', 'sdk')).toBe('/doc/1/start?collection=sdk#intro')
  expect(collectionHref('https://example.com/doc', 'sdk')).toBe('https://example.com/doc')
  expect(collectionHref('/home/post/1', 'sdk')).toBe('/home/post/1')
})

it('正文归属按嵌套节点的文章 ID 判定', () => {
  const tree = {
    tabs: [
      {
        id: 'tab',
        type: 'tab' as const,
        pins: [],
        groups: [
          {
            id: 'group',
            type: 'group' as const,
            pages: [{ id: 'page', type: 'page' as const, docId: 'article' }],
          },
        ],
      },
    ],
  }
  expect(hasDoc(tree, 'article')).toBe(true)
  expect(hasDoc(tree, 'page')).toBe(false)
})

it('只使用当前集合的唯一公开页面地址，不从节点 ID 推断文章路径', () => {
  const page = {
    id: 'stable-node',
    type: 'PAGE' as const,
    docId: 'article',
    href: '/home/doc/42/intro',
  }
  const group = { id: 'group', type: 'GROUP' as const, pages: [page] }
  const tab = { id: 'tab', type: 'TAB' as const, pins: [], groups: [group] }
  const tree = { tabs: [tab] }
  expect(publicNodePath(tree, 'home', page.id)).toBe('/doc/42/intro')
  expect(publicNodePath(tree, 'other', page.id)).toBeNull()
  expect(publicNodePath(tree, 'home', 'article')).toBeNull()
  expect(publicNodePath(tree, 'home', group.id)).toBeNull()
  expect(publicNodePath({ tabs: [tab, tab] }, 'home', page.id)).toBeNull()
  expect(publicNodePath({ tabs: [] }, 'home', page.id)).toBeNull()
  expect(
    publicNodePath({ tabs: [{ ...tab, groups: [], pins: [page] }] }, 'home', page.id),
  ).toBeNull()
})

it('单点授权只允许当前社区的指定 Page 直达', () => {
  const page = { id: 'setup', type: 'PAGE' as const, docId: 'article', href: '/home/doc/23/setup' }
  expect(publicPagePath(page, 'home', 'setup')).toBe('/doc/23/setup')
  expect(publicPagePath(page, 'home', 'different')).toBeNull()
  expect(publicPagePath(page, 'other', 'setup')).toBeNull()
  expect(publicPagePath({ ...page, type: 'LINK' }, 'home', 'setup')).toBeNull()
  expect(publicPagePath(null, 'home', 'setup')).toBeNull()
})
