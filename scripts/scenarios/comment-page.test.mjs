import assert from 'node:assert/strict'
import test from 'node:test'

import { summarizePageSql } from '../../frontend/e2e/fixtures/graphql-evidence.ts'
import { browserMarkdown, creditBrowser } from './summary.mjs'

test('评论翻页仅累加完整且唯一的数据库窗口', () => {
  const query = (name, requestId, sqlCount) => ({
    name,
    succeeded: true,
    sql: { requestId, sqlCount, status: 'collected' },
  })
  const page = query('PagedComments', 'request-1', 37)
  const viewer = query('CommentViewerStates', 'request-2', 2)
  assert.deepEqual(summarizePageSql([page, viewer]), { status: 'collected', count: 39 })
  for (const operations of [
    [],
    [page, { ...viewer, succeeded: false }],
    [page, { ...viewer, sql: undefined }],
    [page, { ...viewer, sql: { ...viewer.sql, status: 'collection-failed' } }],
    [page, { ...viewer, sql: { ...viewer.sql, requestId: 'request-1' } }],
    [page, { ...viewer, sql: { ...viewer.sql, sqlCount: null } }],
  ]) {
    assert.deepEqual(summarizePageSql(operations), { status: 'not-collected' })
  }
})

test('浏览器报告保留偏移和游标身份窗口，未采集的 SQL 没有总数', () => {
  const key = 'comment-page'
  const plan = { scenarios: { 'comment.page': { e2e: [key] } } }
  const observations = ['offset', 'cursor'].flatMap((mode) =>
    ['guest', 'member'].map((identity) => ({
      mode,
      identity,
      pageSql:
        identity === 'guest' ? { status: 'collected', count: 37 } : { status: 'not-collected' },
    })),
  )
  const attempt = (windows) => ({
    key,
    attempt: 0,
    status: 'passed',
    evidence: { 'comment.page': { observations: windows } },
  })
  assert.equal(creditBrowser(plan, [attempt(observations.slice(1))])[0].status, 'collection-failed')
  const [result] = creditBrowser(plan, [attempt(observations)])
  assert.equal(result.status, 'passed')
  assert.deepEqual(result.pageSql, [
    { profile: 'offset/guest', status: 'collected', sqlCount: 37 },
    { profile: 'offset/member', status: 'not-collected' },
    { profile: 'cursor/guest', status: 'collected', sqlCount: 37 },
    { profile: 'cursor/member', status: 'not-collected' },
  ])
  const md = browserMarkdown({ results: [result], misses: [], missing: [] })
  assert.match(md, /offset\/guest · 页面 SQL 37/)
  assert.match(md, /cursor\/member · 页面 SQL not-collected/)
})
