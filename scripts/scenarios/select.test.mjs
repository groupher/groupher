import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'

import { makePlan, readBudgets } from './select.mjs'

const e2e = (key, source) => [key, { key, source, selection: `[fullstack] › ${source} › test` }]
const units = {
  e2e: new Map([
    e2e('votes', 'community/post/votes.live.spec.ts:10'),
    e2e('about', 'community/about.live.spec.ts:3'),
  ]),
  sql: new Map([
    [
      'comment.page/author-scaling',
      { source: 'backend/api/test/performance/comments/page_test.exs' },
    ],
  ]),
  bundle: new Map([
    ['post-detail', { app: 'community', source: 'scripts/scenarios/bundle/targets.json' }],
  ]),
}
const bundle = { targets: ['post-detail'] }
const entries = [
  { id: 'post.upvote', registry: 'post.json', checks: { e2e: { tests: ['votes'] }, bundle } },
  { id: 'post.detail', registry: 'post.json', checks: { bundle } },
  { id: 'community.about', registry: 'community.json', checks: { e2e: { tests: ['about'] } } },
  {
    id: 'comment.page',
    registry: 'comment.json',
    checks: { sql: { cases: ['author-scaling'] } },
    triggers: ['frontend/core/query/viewer.ts'],
  },
]
const choose = (files = [], options = {}) => makePlan({ entries, units, files, ...options })

test('收件箱领域变更选择双账号隔离与私有编辑执行键，无关路径不触发', () => {
  const [entry] = JSON.parse(
    readFileSync(new URL('../../scenarios/registry/accounts.json', import.meta.url)),
  )
  const keys = [
    'community.account.inbox-isolation',
    'community.account.inbox-private-edit',
    'community.account.inbox-private-post',
    'community.account.inbox-private-ticket',
  ]
  const source = 'community/inbox.live.spec.ts'
  const select = (...files) =>
    makePlan({
      entries: [{ ...entry, registry: 'accounts.json' }],
      units: {
        e2e: new Map(
          keys.map((key, index) =>
            e2e(
              key,
              (key.endsWith('private-ticket') ? 'community/private-ticket.live.spec.ts' : source) +
                ':' +
                (index + 1),
            ),
          ),
        ),
      },
      files,
    })

  for (const file of [
    'frontend/core/ui/AccountUnit/Inbox.tsx',
    'frontend/core/query/inboxOperation.ts',
    'backend/api/lib/groupher_server/messaging/notification_read.ex',
    'backend/api/lib/groupher_server_web/schema/account/account_mutations.ex',
    'backend/api/schema.graphql',
    'frontend/e2e/fixtures/private-member.ts',
  ]) {
    const plan = select(file)
    assert.deepEqual(plan.scenarios, { 'accounts.inbox': { e2e: keys } })
    assert.deepEqual(Object.keys(plan.selected.e2e), keys)
  }

  const inbox = select('frontend/e2e/scenarios/community/inbox.live.spec.ts')
  assert.deepEqual(inbox.scenarios, { 'accounts.inbox': { e2e: keys.slice(0, 3) } })
  const ticket = 'community.account.inbox-private-ticket'
  const ticketPlan = select('frontend/e2e/scenarios/community/private-ticket.live.spec.ts')
  assert.deepEqual(ticketPlan.scenarios, { 'accounts.inbox': { e2e: [ticket] } })
  assert.deepEqual(select('docs/feature/messaging/roadmap/inbox-and-delivery.md').selected, {})
})

test('候选删除 SQL 预算后仍按基线选择，现存分区的解析及读取错误继续抛出', (t) => {
  const root = mkdtempSync(join(tmpdir(), 'scenario-budgets-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))
  const dir = join(root, 'scenarios/budgets')
  mkdirSync(dir, { recursive: true })
  const sql = join(dir, 'sql.json')
  writeFileSync(sql, readFileSync(new URL('../../scenarios/budgets/sql.json', import.meta.url)))
  writeFileSync(join(dir, 'bundle.json'), JSON.stringify({ budgets: [] }))
  rmSync(sql)

  const file = 'backend/api/test/groupher_server_web/mutation/cms/community_subscription_test.exs'
  const plan = choose([file], { budgets: readBudgets('HEAD', root) })
  assert.deepEqual(Object.keys(plan.selected.sql), ['comment.page/author-scaling'])

  writeFileSync(sql, '{')
  assert.throws(() => readBudgets('HEAD', root), SyntaxError)
  writeFileSync(sql, '{}')
  assert.throws(() => readBudgets('HEAD', root), /预算分区无效/)
  rmSync(sql)
  mkdirSync(sql)
  assert.throws(() => readBudgets('HEAD', root), { code: 'EISDIR' })
})

test('订阅回归文件按实际预算只触发评论作者 SQL，文档及相邻目录不触发', () => {
  const file = 'backend/api/test/groupher_server_web/mutation/cms/community_subscription_test.exs'
  const budgets = JSON.parse(
    readFileSync(new URL('../../scenarios/budgets/sql.json', import.meta.url), 'utf8'),
  ).budgets
  const plan = choose([file, 'docs/migrations/subs-s0-1.md', 'docs/migrations/subs.md'], {
    budgets,
  })
  const key = 'comment.page/author-scaling'
  assert.deepEqual(Object.keys(plan.selected), ['sql'])
  assert.deepEqual(Object.keys(plan.selected.sql), [key])
  assert.deepEqual(plan.selected.sql[key].reasons, [file + '（预算触发）'])
  assert.deepEqual(plan.scenarios, { 'comment.page': { sql: [key] } })
  assert.deepEqual(
    choose(['docs/migrations/subs.md', 'backend/api-other/test.exs'], { budgets }).selected,
    {},
  )
  assert.deepEqual(choose([file], { budgets, checks: ['bundle'] }).selected, {})
})

test('预算按执行器和键隔离，同键多条触发路径只登记一次并保留共享归属', () => {
  const budgets = [
    { check: 'bundle', key: 'post-detail', triggers: ['fixtures/one'] },
    { check: 'bundle', key: 'post-detail', triggers: ['fixtures/two', 'fixtures/one'] },
    { check: 'sql', key: 'comment.page/author-scaling', triggers: ['fixtures/other'] },
  ]
  const plan = choose(['fixtures/one', 'fixtures/two/input'], { budgets })
  assert.deepEqual(Object.keys(plan.selected), ['bundle'])
  assert.deepEqual(Object.keys(plan.selected.bundle), ['post-detail'])
  assert.deepEqual(plan.selected.bundle['post-detail'].owners, ['post.upvote', 'post.detail'])
  assert.deepEqual(plan.selected.bundle['post-detail'].reasons, [
    'fixtures/one（预算触发）',
    'fixtures/two/input（预算触发）',
  ])
  assert.deepEqual(Object.keys(choose(['fixtures/other'], { budgets }).selected), ['sql'])
})

test('无触发字段也选择所属领域的原生用例', () => {
  const plan = choose(['frontend/community/src/routes/$community/post/$id.tsx'])
  assert.deepEqual(Object.keys(plan.selected.e2e), ['votes', 'about'])
  assert.deepEqual(plan.selected.bundle['post-detail'].owners, ['post.upvote', 'post.detail'])
  assert.equal(plan.selected.sql, undefined)
})

test('仅改原生测试、目标文件或预算也能选择所有受影响引用', () => {
  assert.equal(
    choose(['frontend/e2e/scenarios/community/post/votes.live.spec.ts']).selected.e2e.votes
      .owners[0],
    'post.upvote',
  )
  assert.equal(
    choose(['scripts/scenarios/bundle/targets.json']).selected.bundle['post-detail'].owners.length,
    2,
  )
  assert.equal(
    choose(['backend/api/test/performance/comments/page_test.exs']).selected.sql[
      'comment.page/author-scaling'
    ].owners[0],
    'comment.page',
  )
  for (const file of [
    'scenarios/budgets/sql.json',
    'scripts/check-pagination-n-plus-one.mjs',
    'pnpm-workspace.yaml',
  ]) {
    assert.ok(choose([file]).selected.sql)
    assert.ok(choose([file]).selected.bundle)
  }
  assert.deepEqual(choose(['scenarios/registry/comment.json']).scenarios['comment.page'].sql, [
    'comment.page/author-scaling',
  ])
})

test('前端字段及共享 Fragment 触发 SQL，业务无关文件明确排除', () => {
  assert.ok(choose(['frontend/core/query/viewer.ts']).selected.sql)
  assert.ok(choose(['frontend/core/lib/graphql/fragments.ts']).selected.sql)
  assert.deepEqual(choose(['README.md']).selected, {})
})

test('Workspace 看板、Ticket 和资产管理路由命中对应 SQL case', () => {
  const key = 'ticket.detail/visibility'
  const entries = [
    { id: 'ticket.detail', registry: 'ticket.json', checks: { sql: { cases: ['visibility'] } } },
    { id: 'assets.reference', registry: 'assets.json', checks: { sql: { cases: ['paged'] } } },
  ]
  const units = {
    sql: new Map([
      [key, { source: 'backend/api/test/performance/tickets/read_test.exs' }],
      [
        'assets.reference/paged',
        { source: 'backend/api/test/performance/assets/references_test.exs' },
      ],
    ]),
  }
  for (const file of [
    'frontend/workspace/src/routes/$community/kanban/ticket/$id.tsx',
    'frontend/core/unit/DsbThread/Kanban/index.tsx',
    'frontend/core/schemas/pages/ticket.ts',
  ]) {
    assert.deepEqual(makePlan({ entries, units, files: [file] }).scenarios['ticket.detail'].sql, [
      key,
    ])
  }
  const assetRoute = 'frontend/workspace/src/routes/$community/assets.tsx'
  assert.deepEqual(makePlan({ entries, units, files: [assetRoute] }).scenarios, {
    'assets.reference': { sql: ['assets.reference/paged'] },
  })
  assert.deepEqual(
    makePlan({ entries, units, files: ['frontend/workspace/src/routes/login.tsx'] }).selected,
    {},
  )
})

test('Blog 场景按实际路由和共享依赖选择，文档变更排除', () => {
  const key = 'blog.collect/matrix'
  const entry = {
    id: 'blog.collect',
    registry: 'blog.json',
    checks: { sql: { cases: ['matrix'] } },
  }
  const units = {
    sql: new Map([
      [key, { source: 'backend/api/test/performance/interaction_s3/entries_test.exs' }],
    ]),
  }
  const choose = (file) => makePlan({ entries: [entry], units, files: [file] })
  for (const file of [
    'frontend/community/src/routes/$community/blog/$id.tsx',
    'backend/api/lib/groupher_server/accounts/collect_folders/persist.ex',
  ]) {
    assert.deepEqual(choose(file).scenarios['blog.collect'].sql, [key])
  }
  assert.deepEqual(choose('README.md').selected, {})
})

test('Bundle 按应用选择，core 变更展开到使用者', () => {
  const source = 'scripts/scenarios/bundle/targets.json'
  const entries = [
    {
      id: 'landing.home',
      registry: 'landing.json',
      checks: { bundle: { targets: ['landing.home'] } },
    },
    { id: 'doc.edit', registry: 'doc.json', checks: { bundle: { targets: ['dash.doc.editor'] } } },
  ]
  const units = {
    bundle: new Map([
      ['landing.home', { app: 'landing', source }],
      ['dash.doc.editor', { app: 'workspace', source }],
    ]),
  }
  const choose = (file) =>
    Object.keys(makePlan({ entries, units, files: [file] }).selected.bundle ?? {})
  assert.deepEqual(choose('frontend/landing/src/routes/index.tsx'), ['landing.home'])
  assert.deepEqual(choose('frontend/workspace/app.config.ts'), ['dash.doc.editor'])
  assert.deepEqual(choose('frontend/core/lib/i18n/en/landing.ts'), [
    'landing.home',
    'dash.doc.editor',
  ])
  assert.deepEqual(choose('backend/api/lib/groupher_server/cms.ex'), [])
})

test('显式共享目标只测一次并且稳定回链', () => {
  const plan = choose([], { ids: ['post.detail'], checks: ['bundle'] })
  assert.equal(Object.keys(plan.selected.bundle).length, 1)
  assert.deepEqual(plan.scenarios['post.upvote'].bundle, ['post-detail'])
  assert.equal(plan.id, choose([], { ids: ['post.detail'], checks: ['bundle'] }).id)
  assert.throws(() => choose([], { ids: ['unknown'] }), /未知业务/)
})

test('定期计划启用原生夜间用例，常规全量仍排除', () => {
  const entry = {
    id: 'comment.page',
    registry: 'comment.json',
    checks: { sql: { cases: ['deep-pagination'] } },
  }
  const key = 'comment.page/deep-pagination'
  const units = { sql: new Map([[key, { key, source: 'comments_test.exs', scheduled: true }]]) }
  const input = { entries: [entry], units, full: true }
  assert.deepEqual(makePlan(input).selected, {})
  assert.deepEqual(Object.keys(makePlan({ ...input, scheduled: true }).selected.sql), [key])
  const affected = {
    entries: [entry],
    units,
    files: ['backend/api/test/example.exs'],
    budgets: [{ check: 'sql', key, triggers: ['backend/api'] }],
  }
  assert.deepEqual(makePlan(affected).selected, {})
  assert.deepEqual(Object.keys(makePlan({ ...affected, scheduled: true }).selected.sql), [key])
})

test('GraphQL 跨规模场景按真实 selection、公共测量器及 nightly 选择', () => {
  const key = 'post.page/selection-scaling'
  const entries = [
    {
      id: 'post.page',
      registry: 'post.json',
      checks: { sql: { cases: ['selection-scaling'] } },
      triggers: [
        'frontend/core/schemas/pages/post.ts',
        'frontend/core/schemas/pages/article.fragments.ts',
      ],
    },
  ]
  const units = {
    sql: new Map([
      [
        key,
        {
          source: 'backend/api/test/performance/graphql/n_plus_one_test.exs',
          expectedSamples: [
            { size: 1, scalePath: 'pagi.offset.size' },
            { size: 20, scalePath: 'pagi.offset.size' },
          ],
        },
      ],
    ]),
  }
  const choose = (files, extra = {}) => makePlan({ entries, units, files, ...extra }).selected.sql
  assert.ok(choose(['frontend/core/schemas/pages/post.ts'])[key])
  assert.ok(choose(['frontend/core/schemas/pages/article.fragments.ts'])[key])
  assert.ok(choose(['backend/api/lib/support/performance/sql_capture.ex'])[key])
  assert.equal(choose(['frontend/core/tailwind/common/utils.css']), undefined)
  assert.ok(choose([], { full: true, scheduled: true })[key])
})

test('Monitor 领域与无关文件均能生成计划，并覆盖 MCP Worker 变更', () => {
  const entry = {
    id: 'monitor.overview',
    registry: 'monitor.json',
    checks: { e2e: { tests: ['monitor'] } },
  }
  const units = { e2e: new Map([e2e('monitor', 'workspace/monitor.live.spec.ts:10')]) }
  const choose = (file) => makePlan({ entries: [entry], units, files: [file] })
  for (const file of [
    'frontend/workspace/src/routes/$community/monitoring/mcp.tsx',
    'frontend/workspace/src/features/monitor/SourceHealthStatus.tsx',
    'backend/api/lib/groupher_server/monitor/findings.ex',
    'backend/mcp/src/producer-health.ts',
  ]) {
    assert.deepEqual(choose(file).scenarios['monitor.overview'].e2e, ['monitor'])
  }
  assert.deepEqual(choose('README.md').selected, {})
})

test('SQL 不因公共 UI 或独立前端 CI 工具全选，显式触发和未知脚本保留', () => {
  for (const file of [
    'frontend/core/constant/thread.ts',
    'frontend/core/tailwind/common/utils.css',
    'frontend/icons/src/index.ts',
    'frontend/community/src/query/articleSurface.ts',
    'scripts/ci/frontend-impact.mjs',
    'scripts/ci/frontend-vitest-history.json',
  ]) assert.equal(choose([file]).selected.sql, undefined, file)
  for (const file of [
    'scripts/ci/unknown.mjs',
    'scripts/scenarios/sql.mjs',
    'backend/api/priv/repo/migrations/20270101_change.exs',
    'backend/api/test/performance/support/sql_case.exs',
    'frontend/core/lib/graphql/generated/graphql.ts',
  ]) assert.ok(choose([file]).selected.sql, file)
  const file = 'scripts/ci/frontend-impact.mjs'
  assert.ok(
    choose([file], {
      budgets: [{ check: 'sql', key: 'comment.page/author-scaling', triggers: [file] }],
    }).selected.sql,
  )
  assert.ok(choose([file], { full: true }).selected.sql)
})
