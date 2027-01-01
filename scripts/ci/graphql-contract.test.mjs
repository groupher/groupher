import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'

const workflow = (name) => readFileSync(`.github/workflows/${name}.yml`, 'utf8')
const backend = workflow('backend-tests')
const graphql = workflow('graphql-contract')

test('PR 和推送都覆盖工作流及测试变更，CI 在生成 SDL 前执行缓存契约检查', () => {
  const events = graphql.split('permissions:')[0]
  for (const event of ['pull_request', 'push']) {
    const paths = events.split(`  ${event}:\n`)[1].split(/\n  \w+:/)[0]
    assert.ok(paths.includes("- 'scripts/**'"))
    assert.ok(paths.includes("- '.github/workflows/**'"))
  }
  const command = '        run: bun test scripts/ci/graphql-contract.test.mjs'
  assert.equal(graphql.split(command).length, 2)
  assert.ok(graphql.indexOf(command) < graphql.indexOf('make be.gen.schema'))
})

test('GraphQL 使用后端相同的 test 依赖键，隔离 dev 与 test 应用并验证输入', () => {
  const dependencyKey = backend.split('      - &restore_test_deps')[1].match(/key: .*backend-beam-deps-v2-.*/)[0]
  assert.ok(graphql.includes(dependencyKey))
  for (const [env, command] of [
    ['dev', 'make be.gen.schema'],
    ['test', 'pnpm run check:graphql-complexity'],
  ]) {
    const key = backend
      .match(/key: backend-app-v1-.*/)[0]
      .replace('${{ env.APP_ENV }}', env)
      .replace('steps.app_inputs', `steps.${env}-inputs`)
    const before = graphql.split(`        run: ${command}`)[0]
    const restore = before.split(`      - name: Identify exact ${env} application inputs`)[1]
    assert.ok(restore.includes(key))
    assert.ok(restore.includes(`path: backend/api/_build/${env}/lib/groupher_server`))
    assert.ok(restore.includes('uses: actions/cache/restore@v6'))
    assert.ok(restore.includes(`MIX_ENV: ${env}\n        run: node scripts/ci/elixir-app-cache.mjs restore`))
    assert.ok(before.includes('git diff --exit-code -- mix.lock'))
    assert.equal(graphql.split(`        run: ${command}`).length, 2)
  }
  assert.ok(graphql.indexOf('make be.gen.schema') < graphql.indexOf('git diff --exit-code -- backend/api/schema.graphql'))
  assert.ok(graphql.includes('pnpm run contract:graphql:generated'))
  assert.ok(graphql.includes('mix graphql.check_pagi_complexity'))
  assert.ok(graphql.includes('contracts/graphql/scripts/graphql-complexity.test.mjs'))
})
