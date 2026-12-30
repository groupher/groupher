import assert from 'node:assert/strict'
import { test } from 'node:test'

import { scope } from './verify-affected.mjs'

test('clean and documentation changes do not start test runners', () => {
  for (const files of [[], ['docs/infra/tooling/validation.md', 'README.md']]) {
    assert.deepEqual(scope(files), { frontend: false, backend: 'skip' })
  }
})

test('the shared Vitest configuration includes auth and gateway', () => {
  for (const file of ['frontend/core/a.ts', 'backend/auth/a.ts', 'infra/dev-gateway/a.ts']) {
    assert.deepEqual(scope([file]), { frontend: true, backend: 'skip' })
  }
})

test('API source and tests use Mix stale, including mixed edits', () => {
  const files = ['backend/api/lib/a.ex', 'backend/api/test/a_test.exs']
  assert.deepEqual(scope(files), { frontend: false, backend: 'stale' })
  assert.deepEqual(scope([...files, 'frontend/community/a.ts']), {
    frontend: true,
    backend: 'stale',
  })
})

test('configuration, migrations and unknown inputs cannot narrow verification', () => {
  for (const file of [
    'config/test.exs',
    'priv/repo/migrations/1.exs',
    'mix.lock',
    'test/test_helper.exs',
  ]) {
    assert.deepEqual(scope(['backend/api/' + file, 'backend/api/lib/a.ex']), {
      frontend: false,
      backend: 'full',
    })
  }
  assert.deepEqual(scope(['packages/contracts/a.ts']), { frontend: true, backend: 'full' })
})

test('登记源码单改和常规源码一样使用 Mix 清单', () => {
  for (const source of [
    'groupher_server_web/graphql/emotion_formatter.ex',
    'helper/emotion_counts.ex',
    'groupher_server/cms/article_path.ex',
    'groupher_server/cms/comments/query.ex',
    'groupher_server/accounts/profiles/query.ex',
    'groupher_server/passport/permissions.ex',
  ]) {
    const file = 'backend/api/lib/' + source
    assert.equal(scope([file]).backend, 'stale')
    assert.equal(scope([file, 'backend/api/config/test.exs']).backend, 'full')
  }
})

test('共享支持代码与追踪配置不缩小常规范围', () => {
  for (const file of [
    'backend/api/lib/support/fixture/user.ex',
    'backend/api/test/support/fixture_isolation_test.exs',
    'scripts/backend-dependencies/runtime.exs',
  ]) {
    assert.equal(scope([file]).backend, 'full')
  }
})
