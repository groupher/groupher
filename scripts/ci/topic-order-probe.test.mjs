import assert from 'node:assert/strict'
import test from 'node:test'
import { context, orders, reconcile } from './topic-order-probe.mjs'

const env = {
  GITHUB_ACTIONS: 'true',
  GITHUB_EVENT_NAME: 'pull_request',
  RUNNER_ENVIRONMENT: 'github-hosted',
  GITHUB_JOB: 'test',
  MIX_ENV: 'test',
  PR_NUMBER: '789',
  GITHUB_RUN_ID: '123',
  GITHUB_RUN_ATTEMPT: '1',
  GITHUB_SHA: 'a'.repeat(40),
  PR_HEAD: 'b'.repeat(40),
  RUNNER_TEMP: '/tmp',
}
test('only dedicated hosted PR test context can create isolated names', () => {
  assert.deepEqual(context(env).databases, [
    'groupher_migration_smoke_topic_123_1_0',
    'groupher_migration_smoke_topic_123_1_1',
  ])
  for (const [key, value] of Object.entries({
    PR_NUMBER: '790',
    MIX_ENV: 'dev',
    GITHUB_RUN_ID: '../x',
    RUNNER_ENVIRONMENT: 'self-hosted',
  }))
    assert.throws(() => context({ ...env, [key]: value }))
})
const fixture = (order) => {
  const events = [
    ...Array.from({ length: 8 }, (_, i) => ({
      name: [
        'test 原话题交接进入本人列表和摘要，读后退订保留历史',
        'test 同一原 P1 经 Gate 隐藏再恢复后，原已读行重新可见',
        'test 启动快照通过真实 P1 与本人命令驱动话题投影和撤销',
        'test 真实话题消费提交 matched 后即时唤醒，重放不重复登记',
        'test 恢复保留已确认的暂停话题理由并交付仍有效的同发生理由',
        'test 恢复排队后原绑定关闭时，话题工作终结且不换范围',
        'test 到达原截止后恢复不会登记话题首页',
        'test 原 P1 未登记话题路由，恢复后启用也不补排话题',
      ][i],
      status: 'excluded',
    })),
    ...order.expected.map((name) => ({ name, status: 'passed', durationUs: 1 })),
  ].map((row) => ({
    ...row,
    file: 'test/groupher_server_web/query/accounts/topic_inbox_joint_test.exs',
    module: 'GroupherServer.Test.Query.Accounts.TopicInboxJointTest',
  }))
  events.push({ suite: {} })
  const text = order.expected
    .flatMap((test) => [
      `.TOPIC_ORDER_START ${JSON.stringify({ test, database: 'own', system_pid: '1234', case_line: 1 })}`,
      `TOPIC_PHASE_DIAG ${JSON.stringify({ test, phase: 'business_total', query_us: 1, secret: 'must not export' })}`,
      `TOPIC_CASE_DIAG ${JSON.stringify({ test, query_us: 1 })}`,
    ])
    .join('\n')
  return { events, text }
}
test('both orders reconcile native identities, excluded count, actual database and phases', () => {
  for (const order of orders) {
    const { text, events } = fixture(order)
    const result = reconcile(text, events, order, 'own')
    assert.equal(result.passed, 2)
    assert.equal(result.excluded, 8)
    assert(!JSON.stringify(result).includes('secret'))
    assert.throws(() => reconcile(text, events, order, 'other'))
    assert.throws(() => reconcile(text, events, { expected: [...order.expected].reverse() }, 'own'))
    assert.throws(() => reconcile(text, events.slice(1), order, 'own'))
    assert.throws(() =>
      reconcile(text.replaceAll('TOPIC_PHASE_DIAG', 'NO_PHASE'), events, order, 'own'),
    )
    const skipped = structuredClone(events)
    skipped[0].status = 'skipped'
    assert.throws(() => reconcile(text, skipped, order, 'own'))
  }
})
