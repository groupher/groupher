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
  version: 2,
  outbox: [row],
  interaction: [],
  other: [],
  writes: { [row.source]: { 'Outbox.send': 1 } },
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
  expect(result.unowned).toContain('cms/new:Jobs.search_index +1')
})

test('EventHub 来源漏登、重复写入与旧关注任务回归均被识别', () => {
  const source = 'accounts/fans/effects'
  const registered = {
    ...inventory,
    writes: { ...inventory.writes, [source]: { 'EventHub.persist': 1 } },
  }
  const ledgers = { ...sources, [source]: 'EventHub.persist(registry, type, 1, payload, meta)' }
  expect(report(registered, ledgers).unowned).toEqual([])
  expect(report(inventory, ledgers).unowned).toContain(source + ':EventHub.persist +1')
  expect(report(registered, { ...ledgers, [source]: '' }).missing).toContain(
    source + ':EventHub.persist -1',
  )
  const duplicate = report(registered, {
    ...ledgers,
    [source]: ledgers[source] + '\n' + ledgers[source] + '\nJobs.account_event(fact)',
  })
  expect(duplicate.unowned).toContain(source + ':EventHub.persist +1')
  expect(duplicate.unowned).toContain(source + ':Jobs.account_event +1')
})

test('同文件替换写入口时，调用总数相同也分别报告缺失与新增', () => {
  const result = report(inventory, {
    ...sources,
    [row.source]:
      'def published, do: Jobs.search_index(:upsert_article, :post, id) # article.published',
  })
  expect(result.missing).toContain(row.source + ':Outbox.send -1')
  expect(result.unowned).toContain(row.source + ':Jobs.search_index +1')
})

test('Home bootstrap 核对门面委派和实际写入，忽略同名文档', () => {
  const home = {
    type: 'session.home.bootstrap',
    source: 'accounts/profiles/session_state',
    entry: 'CMS.communities_subscribe_default_ifnot',
    receiver: 'CMS.Communities.Subscriptions.Setup',
    phase: 'S0.1',
    decision: '专用保留',
    via: [
      {
        source: 'cms',
        anchors: [
          'defdelegate communities_subscribe_default_ifnot(arg1), to: GroupherServer.CMS.Communities, as: :subscribe_default_ifnot',
        ],
      },
      { source: 'cms/communities', anchors: ['SubscriptionsSetup.subscribe_default_ifnot(user)'] },
    ],
  }
  const registered = {
    ...inventory,
    other: [home],
    writes: { ...inventory.writes, [home.source]: { [home.entry]: 1 } },
  }
  const code = {
    ...sources,
    [home.source]: 'def bootstrap(user), do: CMS.communities_subscribe_default_ifnot(user)',
    cms: 'defdelegate communities_subscribe_default_ifnot(arg1),\n  to: GroupherServer.CMS.Communities,\n  as: :subscribe_default_ifnot',
    'cms/communities': 'SubscriptionsSetup.subscribe_default_ifnot(user)',
  }
  expect(report(registered, code)).toMatchObject({ missing: [], unowned: [] })
  expect(report(inventory, code).unowned).toContain(home.source + ':' + home.entry + ' +1')
  const changed = report(registered, {
    ...code,
    cms:
      '@doc "' +
      home.via[0].anchors[0] +
      '"\n' +
      code.cms.replace(':subscribe_default_ifnot', ':subscribe'),
    'cms/communities': 'SubscriptionsSetup.subscribe_ifnot(user)',
  })
  expect(changed.missing).toContain(
    home.type + ':' + home.source + ':' + home.entry + ':cms:' + home.via[0].anchors[0],
  )
  expect(changed.missing).toContain(
    home.type + ':' + home.source + ':' + home.entry + ':cms/communities:' + home.via[1].anchors[0],
  )
})
