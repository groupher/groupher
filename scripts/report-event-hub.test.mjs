import { expect, test } from 'bun:test'
import { report } from './report-event-hub.mjs'

const row = {
  type: 'article.published',
  worker: 'CMSOutboxArticle',
  source: 'cms/articles/effects',
  entry: 'published',
  receiver: 'Article',
  phase: 'E6.4',
  decision: '复用',
}
const inventory = {
  version: 1,
  outbox: [row],
  interaction: [],
  other: [],
  writes: { [row.source]: 1 },
}
const sources = {
  'cms/outbox/worker_registry':
    '{type, "GroupherServer.Jobs.CMSOutboxArticle"} when type in ["article.published"] -> true',
  [row.source]: 'def published, do: CMS.Outbox.send(%{event: "article.published"})',
  'cms/example': '@doc """\n CMS.Outbox.send(attrs)\n"""\n# Jobs.search_index(action, thread, id)',
}

test('登记与实际路径匹配，忽略文档示例和注释', () => {
  expect(report(inventory, sources)).toMatchObject({
    routes: 1,
    paths: 1,
    missing: [],
    unknown: [],
    duplicate: [],
    unowned: [],
  })
})

test('漏登、错误路由、重复登记及无归属写入口进入报告', () => {
  expect(report({ ...inventory, outbox: [] }, sources).missing).toContain(row.type)
  const wrong = { ...row, worker: 'Unexpected' }
  const result = report(
    { ...inventory, outbox: [wrong, wrong] },
    {
      ...sources,
      'cms/new': 'Jobs.search_index(action, thread, id)',
    },
  )
  expect(result.unknown).toContain('article.published:Unexpected')
  expect(result.duplicate).toHaveLength(1)
  expect(result.unowned).toContain('cms/new +1')
})
