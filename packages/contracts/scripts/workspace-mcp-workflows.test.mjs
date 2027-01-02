import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  copyFileSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { test } from 'node:test'
import { runInNewContext } from 'node:vm'

import { registry, repoRoot } from './registry.mjs'
import { classify } from '../../../scripts/ci/pr-plan.mjs'

const workflow = (name) =>
  Bun.YAML.parse(readFileSync(path.join(repoRoot, `.github/workflows/${name}.yml`), 'utf8'))
const build = workflow('build-workspace')
const release = workflow('deploy-workspace-worker')
const contracts = workflow('backend-tests')
const catalog = 'packages/contracts/mcp/tools.contract.json'
const manifest = 'backend/mcp/src/manifest.ts'
const matches = (patterns, files) =>
  files.some((file) =>
    patterns.reduce((matched, pattern) => {
      const negated = pattern.startsWith('!')
      return path.matchesGlob(file, negated ? pattern.slice(1) : pattern) ? !negated : matched
    }, false),
  )
const triggered = (config, event, files, branch = 'dev') => {
  if (event === 'workflow_dispatch') return Object.hasOwn(config.on, event)
  const trigger = config.on[event]
  return (
    !!trigger &&
    (!trigger.branches || trigger.branches.includes(branch)) &&
    matches(trigger.paths, files)
  )
}

test('统一 PR 入口按 MCP 契约选择 Workspace，dev 发布保留精确路径边界', () => {
  const entry = workflow('pr-verification')
  assert.ok(Object.hasOwn(entry.on, 'pull_request'))
  assert.equal(entry.jobs['build-workspace'].uses, './.github/workflows/build-workspace.yml')
  assert.equal(entry.jobs['backend-test'].uses, './.github/workflows/backend-tests.yml')
  assert.ok(entry.jobs.backend.needs.includes('backend-test'))
  for (const config of [build, release, contracts]) {
    assert.equal(Object.hasOwn(config.on, 'pull_request'), false)
    assert.ok(Object.hasOwn(config.on, 'workflow_call'))
  }
  for (const config of [build, release]) {
    assert.equal(triggered(config, 'push', [catalog]), true)
    assert.equal(triggered(config, 'push', [manifest]), false)
    assert.equal(triggered(config, 'push', ['backend/mcp/src/feedback.ts']), false)
    assert.equal(triggered(config, 'push', ['packages/contracts/notice.json']), false)
    assert.equal(triggered(config, 'push', [manifest, 'frontend/workspace/src/app.ts']), true)
    assert.deepEqual(config.on.push.paths.filter((entry) => entry.includes('contracts')), [catalog])
    assert.deepEqual(config.on.push.branches, ['dev'])
    assert.equal(triggered(config, 'push', [catalog], 'main'), false)
  }
  const catalogPlan = classify([{ status: 'M', paths: [catalog] }])
  assert.ok(catalogPlan.buildTargets.includes('workspace'))
  assert.equal(catalogPlan.domains.backend.selected, true)
  assert.ok(catalogPlan.targets.frontend.includes('workspace'))
  // 未生成目录的 manifest 变动仍进入后端契约核验，不能绕过 catalog freshness。
  const manifestPlan = classify([{ status: 'M', paths: [manifest] }])
  assert.equal(manifestPlan.domains.backend.selected, true)
  assert.equal(triggered(contracts, 'push', [manifest]), true)
})

test('release validation checks the MCP catalog unconditionally at the checked out revision', () => {
  const validate = release.jobs.validate
  assert.equal(validate.if, undefined)
  const steps = validate.steps
  const installIndex = steps.findIndex((step) => step.run === 'pnpm install --frozen-lockfile')
  const checkIndex = steps.findIndex((step) => step.run === 'pnpm contracts:check --only mcp-tools')
  assert.equal(checkIndex, installIndex + 1)
  assert.equal(steps[checkIndex].if, undefined)
  assert.equal(steps[checkIndex]['continue-on-error'], undefined)
  assert.equal(
    steps.find((step) => step.uses?.startsWith('actions/checkout@')).with?.ref,
    undefined,
  )
  assert.equal(release.jobs.deploy.needs, 'validate')
  assert.equal(registry.find((entry) => entry.name === 'mcp-tools').outputs.length, 1)
})

test('PR validation, dev push release and explicit manual confirmation retain their rules', () => {
  assert.equal(triggered(release, 'workflow_dispatch', []), true)
  assert.deepEqual(release.on.workflow_dispatch.inputs.confirm_production_release, {
    description: 'Confirm Workspace cutover prerequisites, domains and service credentials',
    required: true,
    type: 'boolean',
    default: false,
  })
  assert.equal(
    runInNewContext(release.jobs.deploy.if, {
      github: { ref: 'refs/heads/dev', event_name: 'push' },
      vars: {},
      inputs: {},
    }),
    false,
  )
  for (const [event, ref, confirm, expected] of [
    ['pull_request', 'refs/pull/1/merge', false, false],
    ['push', 'refs/heads/dev', false, true],
    ['push', 'refs/heads/main', false, false],
    ['workflow_dispatch', 'refs/heads/dev', false, false],
    ['workflow_dispatch', 'refs/heads/dev', true, true],
    ['workflow_dispatch', 'refs/heads/main', true, false],
  ]) {
    assert.equal(
      runInNewContext(release.jobs.deploy.if, {
        github: { ref, event_name: event },
        vars: { WORKSPACE_PRODUCTION_ENABLED: 'true' },
        inputs: { confirm_production_release: confirm },
      }),
      expected,
      `${event} ${ref} confirmation=${confirm}`,
    )
  }
})

const fixture = () => {
  const root = mkdtempSync(path.join(tmpdir(), 'groupher-workspace-mcp-'))
  const entry = registry.find((entry) => entry.name === 'mcp-tools')
  for (const file of [
    ...entry.inputs,
    ...entry.outputs,
    entry.generator,
    'packages/contracts/package.json',
    'packages/contracts/notice.json',
    'packages/contracts/scripts/contracts.mjs',
    'packages/contracts/scripts/registry.mjs',
  ]) {
    mkdirSync(path.dirname(path.join(root, file)), { recursive: true })
    copyFileSync(path.join(repoRoot, file), path.join(root, file))
  }
  symlinkSync(path.join(repoRoot, 'node_modules'), path.join(root, 'node_modules'), 'dir')
  symlinkSync(
    path.join(repoRoot, 'backend/mcp/node_modules'),
    path.join(root, 'backend/mcp/node_modules'),
    'dir',
  )
  return root
}
const run = (root, mode) =>
  spawnSync('bun', ['packages/contracts/scripts/contracts.mjs', mode, '--only', 'mcp-tools'], {
    cwd: root,
    encoding: 'utf8',
  })

test(
  'release check accepts synchronized manifest and rejects omitted or manually changed outputs',
  { timeout: 30000 },
  () => {
    const root = fixture()
    try {
      assert.equal(run(root, 'check').status, 0)
      const catalogDir = path.dirname(path.join(root, catalog))
      rmSync(catalogDir, { recursive: true })
      assert.notEqual(run(root, 'check').status, 0)
      assert.equal(run(root, 'generate').status, 0)
      assert.equal(run(root, 'check').status, 0)
      const source = path.join(root, manifest)
      writeFileSync(
        source,
        readFileSync(source, 'utf8').replace(
          '...capability,',
          "...capability, title: 'Changed title',",
        ),
      )
      const omitted = run(root, 'check')
      assert.notEqual(omitted.status, 0)
      assert.match(omitted.stdout + omitted.stderr, /mcp\/tools\.contract\.json changed/)
      assert.equal(run(root, 'generate').status, 0)
      assert.equal(run(root, 'check').status, 0)
      for (const output of registry.find((entry) => entry.name === 'mcp-tools').outputs) {
        const file = path.join(root, output)
        const original = readFileSync(file, 'utf8')
        rmSync(file)
        const missing = run(root, 'check')
        assert.notEqual(missing.status, 0)
        assert.ok((missing.stdout + missing.stderr).includes(`Missing output: ${output}`))
        writeFileSync(file, original)
        const data = JSON.parse(original)
        data.tools[0].title = 'tampered'
        writeFileSync(file, JSON.stringify(data))
        const changed = run(root, 'check')
        assert.notEqual(changed.status, 0)
        assert.ok((changed.stdout + changed.stderr).includes(`${output} changed`))
        writeFileSync(file, original)
      }
      writeFileSync(path.join(root, 'packages/contracts/notice.json'), '{}')
      assert.equal(run(root, 'check').status, 0)
    } finally {
      rmSync(root, { recursive: true, force: true })
    }
  },
)
