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

test('只取消同一工作流同一 PR 的旧运行，推送和手动触发按 attempt 隔离', () => {
  for (const name of ['build-community', 'graphql-contract', 'api-release-image', 'icons']) {
    const header = workflow(name).split('jobs:')[0]
    assert.ok(header.includes("group: ${{ github.event_name == 'pull_request' && format('ci-pr-{0}-{1}', github.workflow, github.event.pull_request.number) || format('ci-run-{0}-{1}', github.run_id, github.run_attempt) }}"))
    assert.ok(header.includes("cancel-in-progress: ${{ github.event_name == 'pull_request' }}"))
  }
})

test('两个 PR 队列按编号和 head SHA 隔离，保留独立检查及工作流取消策略', () => {
  const jobs = [
    ['graphql-contract', 'contract', 'schema-docs', 'SDL freshness and frontend operations'],
    ['documentation', 'documentation', 'schema-docs', 'Validate source documentation'],
    ['dev-hub', 'validate', 'devhub-icons', 'Validate Dev Hub'],
    ['icons', 'contracts', 'devhub-icons', null],
  ]
  for (const [file, job, group, check] of jobs) {
    const source = workflow(file)
    const block = source.split(`\n  ${job}:\n`)[1].split(/\n  [\w-]+:/)[0]
    const key = `format('ci-short-${group}-{0}-{1}', github.event.pull_request.number, github.event.pull_request.head.sha)`
    const fallback = "format('ci-short-run-{0}-{1}', github.run_id, github.run_attempt)"
    assert.ok(block.includes(`group: \${{ github.event_name == 'pull_request' && ${key} || ${fallback} }}`))
    assert.ok(block.includes('      queue: max'))
    assert.doesNotMatch(block, /cancel-in-progress:|^    (?:if|needs|continue-on-error):/m)
    if (check) assert.ok(block.includes(`    name: ${check}`))
    if (file === 'documentation' || file === 'dev-hub') {
      assert.match(source.split('jobs:')[0], /concurrency:\n  group: .+\n  cancel-in-progress: true/)
    }
  }
  assert.doesNotMatch(workflow('icons').split('\n  artifact-bundle:')[1], /concurrency:/)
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


test('仅 #789 同一 head 的六项检查按应用配对，其他事件按 run/attempt 独立', () => {
  for (const app of ['apply', 'landing', 'workspace']) {
    for (const [file, job] of [[`build-${app}`, 'build'], [`deploy-${app}-worker`, 'validate']]) {
      const source = workflow(file)
      const block = source.split(`\n  ${job}:\n`)[1].split(/\n  [\w-]+:/)[0]
      const key = `format('ci-short-app-${app}-{0}-{1}', github.event.pull_request.number, github.event.pull_request.head.sha)`
      const fallback = "format('ci-short-app-run-{0}-{1}', github.run_id, github.run_attempt)"
      assert.ok(block.includes(`group: \${{ github.event_name == 'pull_request' && github.event.pull_request.number == 789 && ${key} || ${fallback} }}`))
      assert.ok(block.includes('      queue: max'))
      assert.doesNotMatch(block, /cancel-in-progress:|^    (?:if|needs|continue-on-error):/m)
      assert.ok(block.includes(`    name: ${job === 'build' ? 'Build' : 'Validate'} `))
      assert.ok(block.includes('pnpm install --frozen-lockfile'))
      if (job === 'build') {
        assert.ok(block.includes(`pnpm run build:prod:${app}`))
        if (app === 'workspace') assert.ok(block.includes('frontend/workspace/build-auth-endpoint.test.ts'))
        if (app === 'apply') assert.ok(block.includes('Verify Site icon license'))
      } else {
        for (const command of ['run type-check', 'run lint', app === 'landing' ? 'run deploy:worker:dry-run' : 'run deploy:dry-run']) assert.ok(block.includes(command))
        assert.ok(source.includes(`group: deploy-${app}-worker-\${{ github.ref }}`))
        const deploy = source.split('\n  deploy:\n')[1]
        assert.doesNotMatch(deploy, /ci-short-|concurrency:/)
        assert.ok(deploy.includes('    needs: validate'))
        const push = app === 'apply' ? "github.event_name == 'push'" : "(github.event_name == 'push' && vars.WORKSPACE_PRODUCTION_ENABLED == 'true')"
        assert.ok(deploy.includes(`    if: github.ref == 'refs/heads/dev' && (${push} || (github.event_name == 'workflow_dispatch' && inputs.confirm_production_release))`))
      }
    }
  }
})
