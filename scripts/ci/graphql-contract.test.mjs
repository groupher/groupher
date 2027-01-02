import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
const workflow = (name) => readFileSync(`.github/workflows/${name}.yml`, 'utf8')
const graphql = workflow('graphql-contract')

test('PR仅由统一入口调用，push仍覆盖原有契约路径', () => {
  const events = graphql.split('permissions:')[0]
  assert.ok(events.includes('  workflow_call:'))
  assert.ok(!events.includes('  pull_request:'))
  for (const p of ["'scripts/**'", "'.github/workflows/**'", "'backend/**'", "'frontend/**'"])
    assert.ok(events.includes(p))
  assert.ok(workflow('pr-verification').includes('uses: ./.github/workflows/graphql-contract.yml'))
})
test('共享领域不使用跨workflow互斥，reusable并发前缀不引用caller名称', () => {
  for (const name of [
    'graphql-contract',
    'documentation',
    'dev-hub',
    'icons',
    'api-release-image',
  ]) {
    const source = workflow(name)
    assert.doesNotMatch(source, /ci-short-schema-docs|ci-short-devhub-icons/)
    assert.doesNotMatch(source.split('jobs:')[0], /github\.workflow/)
  }
})
test('SDL、文档与生成类型、预算回放各自保留实际检查并独立执行', () => {
  const schema = graphql.split('\n  schema:\n')[1].split('\n  operations:\n')[0]
  const operations = graphql.split('\n  operations:\n')[1].split('\n  replay:\n')[0]
  const replay = graphql.split('\n  replay:\n')[1]
  for (const cmd of [
    'make be.gen.schema',
    'git diff --exit-code -- backend/api/schema.graphql',
    'mix graphql.check_pagi_complexity',
  ])
    assert.ok(schema.includes(cmd))
  for (const cmd of [
    'pnpm run contract:graphql',
    'pnpm run graphql:codegen',
    'pnpm run contract:graphql:generated',
    'schemas/pages/pages.schema.test.ts',
    'schemas/feature.schema.test.ts',
    'src/query/queries.test.ts',
  ])
    assert.ok(operations.includes(cmd))
  for (const cmd of [
    'pnpm run check:graphql-complexity',
    'contracts/graphql/scripts/graphql-complexity.test.mjs',
  ])
    assert.ok(replay.includes(cmd))
  assert.ok(!operations.includes('setup-beam'))
  assert.ok(!graphql.includes('    needs:'))
})
test('dev与test编译产物隔离，生成和回放前验证精确输入', () => {
  for (const [env, command] of [
    ['dev', 'make be.gen.schema'],
    ['test', 'pnpm run check:graphql-complexity'],
  ]) {
    const before = graphql.split(`        run: ${command}`)[0]
    const restore = before.split(`      - name: Identify exact ${env} application inputs`)[1]
    assert.ok(restore.includes(`path: backend/api/_build/${env}/lib/groupher_server`))
    assert.ok(restore.includes(`key: backend-app-v1-${env}-`))
    assert.ok(
      restore.includes(
        `MIX_ENV: ${env}\n        run: node scripts/ci/elixir-app-cache.mjs restore`,
      ),
    )
  }
})

test('同步dev保留完整Phoenix/MCP合同且所有后端调用均执行', () => {
  const backend = workflow('backend-tests'),
    integration = backend.split('\n  integration:\n')[1].split('\n  plan:')[0]
  assert.ok(integration.includes('run: pnpm run contracts:check'))
  assert.equal(backend.split('run: pnpm run contracts:check').length, 2)
  assert.ok(
    integration.indexOf('Prepare JavaScript, compile application') <
      integration.indexOf('run: pnpm run contracts:check'),
  )
  assert.ok(integration.includes('MIX_ENV: test'))
  for (const file of ['build-workspace', 'deploy-workspace-worker']) {
    const header = workflow(file).split('jobs:')[0]
    assert.ok(header.includes("'packages/contracts/mcp/tools.contract.json'"))
    assert.ok(!header.includes('  pull_request:'))
  }
})

test('同PR的能力调用拥有独立互斥键，dev/test与schema/replay不会互相取消', () => {
  for (const name of ['backend-tests', 'graphql-contract']) {
    const header = workflow(name).split('jobs:')[0]
    assert.ok(header.includes("inputs.ci-scope || 'all'"))
  }
})
