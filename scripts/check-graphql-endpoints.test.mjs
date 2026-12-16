import assert from 'node:assert/strict'
import test from 'node:test'

import { identify } from './check-graphql-endpoints.mjs'

test('识别旧执行入口、现行文档和环境覆盖', () => {
  const legacy = identify('frontend/community/cloudflare.config.ts', 25, 'url = "/graphiql"')
  assert.equal(legacy.status, '迁移')
  assert.equal(legacy.target, '/graphiql')
  assert.equal(legacy.owner, 'frontend/community')
  assert.equal(identify('docs/infra/service-endpoints.md', 1, '/graphiql').status, '迁移')

  const override = identify(
    'frontend/apply/src/server/graphql.ts',
    36,
    'process.env.GRAPHQL_ENDPOINT',
  )
  assert.equal(override.status, '核对部署值')
  assert.deepEqual(override.envKeys, ['GRAPHQL_ENDPOINT'])
})

test('只保留明确的 IDE 声明、测试及历史记录', () => {
  const router = 'backend/api/lib/groupher_server_web/router.ex'
  const ide = 'get("/graphiql", GroupherServerWeb.Controller.GraphQLPlayground, :show)'
  assert.equal(identify(router, 1, ide).status, '保留')
  assert.equal(identify(router, 1, 'get("/graphiql", Other, :execute)').status, '迁移')
  assert.equal(identify(router, 2, 'forward("/graphiql", Absinthe.Plug)').status, '迁移')
  assert.equal(identify('docs/deploy/roadmap/plan.md', 2, '/graphiql').purpose, '历史记录')
  assert.equal(
    identify(
      'docs/architecture/graphql-execution.md',
      8,
      '| `/graphiql`     | 由 Phoenix 渲染 Playground HTML |',
    ).purpose,
    'IDE',
  )
  assert.equal(identify('frontend/new/consumer.ts', 3, 'fetch("/graphiql/subpath")').status, '迁移')
})

test('区分普通执行、Mock、Seed 和专用凭据', () => {
  assert.equal(identify('frontend/new/consumer.ts', 1, 'fetch("/graphql")').target, '/graphql')
  assert.equal(
    identify('frontend/mock-server/src/index.js', 1, 'MOCK_GRAPHQL_PATH ?? "/graphql"').purpose,
    'Mock',
  )
  assert.equal(
    identify('local/dev-hub/src/server/seed/graphql.ts', 1, '"/seed/graphql"').purpose,
    'Seed',
  )
  assert.equal(
    identify('packages/route-contract/src/index.ts', 1, '"/api/graphql"').purpose,
    '专用凭据',
  )
})
