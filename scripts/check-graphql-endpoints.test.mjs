import assert from 'node:assert/strict'
import test from 'node:test'

import { identify } from './check-graphql-endpoints.mjs'

function identifyOne(path, line, source) {
  const entries = identify(path, line, source)
  assert.equal(entries.length, 1)
  return entries[0]
}

test('识别旧执行入口、现行文档和环境覆盖', () => {
  const legacy = identifyOne('frontend/community/cloudflare.config.ts', 25, 'url = "/graphiql"')
  assert.equal(legacy.status, '迁移')
  assert.equal(legacy.target, '/graphiql')
  assert.equal(legacy.owner, 'frontend/community')
  assert.equal(identifyOne('docs/infra/service-endpoints.md', 1, '/graphiql').status, '迁移')

  const override = identifyOne(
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
  assert.equal(identifyOne(router, 1, ide).status, '保留')
  assert.equal(identifyOne(router, 1, 'get("/graphiql", Other, :execute)').status, '迁移')
  assert.equal(identifyOne(router, 2, 'forward("/graphiql", Absinthe.Plug)').status, '迁移')
  const apiTest = 'infra/edge-router/src/api.test.ts'
  assert.equal(identifyOne(apiTest, 3, "['/graphiql', false],").purpose, 'IDE 合同测试')
  assert.equal(identifyOne(apiTest, 4, "fetch('/graphiql')").status, '迁移')
  assert.equal(identifyOne('docs/deploy/roadmap/plan.md', 2, '/graphiql').purpose, '历史记录')
  assert.equal(
    identifyOne(
      'docs/architecture/graphql-execution.md',
      8,
      '| `/graphiql`     | 由 Phoenix 渲染 Playground HTML |',
    ).purpose,
    'IDE',
  )
  assert.equal(
    identifyOne('frontend/new/consumer.ts', 3, 'fetch("/graphiql/subpath")').status,
    '迁移',
  )
})

test('区分普通执行、Mock、Seed 和专用凭据', () => {
  assert.equal(identifyOne('frontend/new/consumer.ts', 1, 'fetch("/graphql")').target, '/graphql')
  assert.equal(
    identifyOne('frontend/mock-server/src/index.js', 1, 'MOCK_GRAPHQL_PATH ?? "/graphql"').purpose,
    'Mock',
  )
  assert.equal(
    identifyOne('local/dev-hub/src/server/seed/graphql.ts', 1, '"/seed/graphql"').purpose,
    'Seed',
  )
  assert.equal(
    identifyOne('packages/route-contract/src/index.ts', 1, '"/api/widget/graphql"').purpose,
    '专用凭据',
  )
})

test('排除模块路径并保留同一行请求与环境覆盖', () => {
  const path = 'frontend/core/query/article.ts'
  assert.deepEqual(
    identify(path, 4, "import { browserGraphQLRequest } from '~/graphql/client'"),
    [],
  )
  assert.deepEqual(identify(path, 5, "} from '../graphql/client'"), [])
  assert.deepEqual(identify(path, 6, "const client = await import('./graphql/client')"), [])
  assert.equal(
    identifyOne(path, 7, "import '~/graphql/client'; fetch('/graphiql/legacy')").status,
    '迁移',
  )
  assert.equal(
    identifyOne(
      path,
      8,
      "const client = require('./graphql/GRAPHQL_ENDPOINT'); process.env.GRAPHQL_ENDPOINT",
    ).status,
    '核对部署值',
  )
})

test('同一行按实际入口分别记录并保留旧入口迁移诊断', () => {
  const path = 'local/dev-hub/src/server/seed/graphql.ts'
  const entries = identify(
    path,
    43,
    "const url = new URL(local ? '/seed/graphql' : '/graphql', phoenix)",
  )
  assert.deepEqual(
    entries.map(({ target }) => target),
    ['/seed/graphql', '/graphql'],
  )
  assert.deepEqual(
    identify(path, 44, "['/api/graphql', '/graphiql/subpath', '/api/graphql', '/mcp/graphql']").map(
      ({ target, status }) => [target, status],
    ),
    [
      ['/api/graphql', '迁移'],
      ['/graphiql', '迁移'],
      ['/mcp/graphql', '正常'],
    ],
  )
})

test('保留对象方法传入的旧执行入口', () => {
  const path = 'frontend/new/consumer.ts'
  for (const source of [
    "api.import('/graphiql/legacy')",
    "api?.require('/graphiql/legacy')",
    "api . import('/graphiql/legacy')",
  ]) {
    assert.equal(identifyOne(path, 1, source).status, '迁移')
  }
})
