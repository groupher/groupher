import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { merge, shardFiles, layout } from '../../frontend/e2e/ci/browser-shards.mjs'
import { readFileSync, mkdtempSync, mkdirSync, writeFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { spawnSync } from 'node:child_process'
import test from 'node:test'
import { withPrHistoryFixtures } from './helpers/pr-history-fixture.mjs'

const workflow = readFileSync('.github/workflows/e2e-scenarios.yml', 'utf8')
test('Home 观测配置保存在工作区外，固定计划检查不受影响', () => {
  assert.ok(workflow.includes('writeFileSync(process.env.RUNNER_TEMP + "/home-consumer-observation.json"'))
  for (const action of ['start', 'finish']) {
    assert.ok(workflow.includes(`home-observation.mjs ${action} "$RUNNER_TEMP/home-consumer-observation.json"`))
  }
})

test('浏览器历史按当前分支的完成运行与成功产物匹配，不要求其他域成功', () => {
  const step = workflow.match(/- name: Restore scheduling observations[^]*?\n      - name:/)[0]
  assert(step.includes('--branch "$HISTORY_BRANCH" --status completed --limit 10'))
  assert(step.includes('actions/artifacts?name=browser-timing-history&per_page=100'))
  assert(step.includes('.expired == false'))
  assert(step.includes('$runs | index($id)'))
  assert(!step.includes('--status success'))
  assert.equal((step.match(/gh run download/g) || []).length, 1)
  const filter = step.match(/jq -r --argjson runs "\$runs" '([^']+)'/)[1]
  const artifact = (id, created_at, expired = false) => ({
    workflow_run: { id },
    created_at,
    expired,
  })
  const result = spawnSync('jq', ['-r', '--argjson', 'runs', '[10,11]', filter], {
    input: JSON.stringify({
      artifacts: [
        artifact(10, '2027-01-01'),
        artifact(11, '2027-01-02'),
        artifact(12, '2027-01-03'),
        artifact(10, '2027-01-04', true),
      ],
    }),
    encoding: 'utf8',
  })
  assert.equal(result.status, 0, result.stderr)
  assert.equal(result.stdout.trim(), '11')
})

const expression = workflow
  .match(/SCENARIO_E2E_WORKERS: \$\{\{ (.+) \}\}/)[1]
  .replace(/inputs\.([a-z]+(?:-[a-z]+)+)/g, (_, key) => `inputs['${key}']`)
// 此表达式只使用 GitHub 与 JavaScript 相同的布尔/属性运算。
const evaluateWorkers = new Function('github', 'inputs', `return (${expression})`)
const workers = (github, inputs) => evaluateWorkers(github, { 'ci-plan-id': '', ...inputs })
for (const [event, inputs, expected] of [
  ['pull_request', {}, '2'],
  ['pull_request', { ssr_only: true }, '1'],
  ['pull_request', { load_only: true }, '1'],
  ['workflow_dispatch', { e2e_workers: '1' }, '1'],
  ['workflow_dispatch', { e2e_workers: '2' }, '2'],
  ['workflow_call', {}, '1'],
  ['push', {}, '1'],
  ['workflow_dispatch', { 'ci-plan-id': 'plan' }, '2'],
  ['merge_group', { 'ci-plan-id': 'plan' }, '2'],
]) {
  test(`${event} ${JSON.stringify(inputs)} 使用 ${expected} worker`, () => {
    assert.equal(workers({ event_name: event }, inputs), expected)
  })
}

test('PR 与手动 full-e2e 都校验原生报告 worker 和版本身份', () => {
  const body = workflow.match(
    /if \[ "\$SSR_ONLY" != true \]; then\n\s+bun -e '([\s\S]*?)'\n\s+fi/,
  )[1]
  const root = mkdtempSync(join(tmpdir(), 'fullstack-workers-'))
  try {
    mkdirSync(join(root, 'full-e2e/e2e'), { recursive: true })
    writeFileSync(join(root, 'scenario-plan.json'), JSON.stringify({ id: 'plan' }))
    for (const [report, expectedStatus] of [
      [{ workers: 2, commit: 'head', plan: 'plan' }, 0],
      [{ workers: 1, commit: 'head', plan: 'plan' }, 1],
      [{ workers: 2, commit: 'wrong', plan: 'plan' }, 1],
      [{ workers: 2, commit: 'head', plan: 'wrong' }, 1],
    ]) {
      writeFileSync(join(root, 'full-e2e/e2e/report.json'), JSON.stringify(report))
      const result = spawnSync(process.execPath, ['-e', body], {
        cwd: root,
        env: { ...process.env, SCENARIO_E2E_WORKERS: '2', SCENARIO_HEAD: 'head' },
      })
      assert.equal(result.status, expectedStatus)
    }
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('仅普通 PR 按文件分片，其他入口保持单次执行', () => {
  const expression = workflow
    .match(/shard: \$\{\{ fromJSON\((.+)\) \}\}/)[1]
    .replace(/inputs\.([a-z]+(?:-[a-z]+)+)/g, (_, key) => `inputs['${key}']`)
  const evaluateShards = new Function(
    'github',
    'inputs',
    'needs',
    `return JSON.parse(${expression})`,
  )
  const shards = (github, inputs) =>
    evaluateShards(
      github,
      { 'ci-plan-id': '', ...inputs },
      { layout: { outputs: { matrix: '["1","2","3"]' } } },
    )
  assert.deepEqual(shards({ event_name: 'pull_request' }, {}), ['1', '2', '3'])
  for (const event_name of ['workflow_dispatch', 'merge_group'])
    assert.deepEqual(shards({ event_name }, { 'ci-plan-id': 'plan' }), ['1', '2', '3'])
  for (const event_name of ['pull_request', 'workflow_dispatch', 'workflow_call']) {
    for (const inputs of [{ ssr_only: true }, { load_only: true }]) {
      assert.deepEqual(shards({ event_name }, inputs), ['single'])
    }
    if (event_name !== 'pull_request') {
      assert.deepEqual(shards({ event_name }, {}), ['single'])
    }
  }
})

test('文件按历史成本动态分配且保持 Monitor/Inbox 与完整覆盖', () => {
  const files = [
    'workspace/monitor.live.spec.ts',
    'community/inbox.live.spec.ts',
    ...Array.from({ length: 10 }, (_, i) => `community/${i}.live.spec.ts`),
  ]
  const plan = layout(files, { 'community/0.live.spec.ts': 100000 })
  assert(plan.shards[0].files.includes(files[0]))
  assert(plan.shards[0].files.includes(files[1]))
  assert.deepEqual(plan.shards.flatMap((shard) => shard.files).sort(), files.sort())
  assert.deepEqual(plan, layout([...files].reverse(), { 'community/0.live.spec.ts': 100000 }))
  const folder = mkdtempSync(join(tmpdir(), 'browser-layout-'))
  const file = join(folder, 'plan.json')
  writeFileSync(file, JSON.stringify(plan))
  const prior = process.env.SCENARIO_SHARD_PLAN
  process.env.SCENARIO_SHARD_PLAN = file
  try {
    for (const shard of plan.shards)
      assert.deepEqual(
        shardFiles(shard.id).testMatch,
        shard.files.map((file) => '**/' + file),
      )
    assert.throws(() => shardFiles('5'))
  } finally {
    if (prior === undefined) delete process.env.SCENARIO_SHARD_PLAN
    else process.env.SCENARIO_SHARD_PLAN = prior
    rmSync(folder, { recursive: true, force: true })
  }
})

test('四片合并核对原生全量清单、身份和尝试，拒绝漏跑、重复与错片', () => {
  const identity = { workflow: 'Full-stack', run: '1', attempt: '1', commit: 'head', base: 'base' }
  const plan = { candidate: 'head', baseline: 'base', id: 'plan', revision: 'head' }
  const inventory = [
    'workspace/monitor',
    'community/about',
    'new/scenario',
    'community/post/comment-page',
  ].map((name) => ({
    key: name,
    file: name + '.live.spec.ts',
  }))
  const allocation = {
    files: inventory.map((row) => row.file).sort(),
    shards: inventory.map((row, i) => ({ id: String(i + 1), files: [row.file] })),
  }
  const shards = inventory.map((sample) => ({
    layout: allocation,
    plan,
    inventory,
    report: {
      ...identity,
      version: 1,
      job: 'scenarios',
      check: 'e2e',
      side: 'candidate',
      mode: 'full',
      plan: plan.id,
      revision: plan.revision,
      lockfile: 'lockfile',
      toolchain: { runtime: 'bun' },
      workers: 2,
      status: 0,
      durationMs: 10,
      samples: [{ ...sample, attempt: 0, status: 'passed' }],
    },
  }))
  const seal = (entries) => {
    for (const { report } of entries) {
      report.artifact = createHash('sha256').update(JSON.stringify(report.samples)).digest('hex')
    }
    return entries
  }
  assert.deepEqual(
    merge(seal(shards), identity).samples.map(({ shard }) => shard),
    [1, 2, 3, 4],
  )
  for (const count of [2, 3]) {
    const allocation = layout(
      inventory.map(({ file }) => file),
      {},
      {},
      {},
      count,
    )
    const grouped = allocation.shards.map((shard) => ({
      ...structuredClone(shards[0]),
      layout: allocation,
      report: {
        ...structuredClone(shards[0].report),
        samples: inventory
          .filter(({ file }) => shard.files.includes(file))
          .map((sample) => ({ ...sample, attempt: 0, status: 'passed' })),
      },
    }))
    assert.equal(merge(seal(grouped), identity).samples.length, inventory.length)
    const missing = structuredClone(grouped)
    missing[0].report.samples.pop()
    assert.throws(() => merge(seal(missing), identity))
    const duplicate = structuredClone(grouped)
    duplicate[0].report.samples.push(duplicate[0].report.samples[0])
    assert.throws(() => merge(seal(duplicate), identity))
  }
  for (const corrupt of [
    (entries) => entries.pop(),
    (entries) => entries[0].report.samples.pop(),
    (entries) => entries[3].report.samples.pop(),
    (entries) => entries[1].report.samples.push(entries[3].report.samples[0]),
    (entries) => {
      entries[3].inventory = entries[3].inventory.slice(0, -1)
    },
    (entries) => {
      entries[3].report.samples[0].file = 'new/scenario.live.spec.ts'
    },
    (entries) => entries[1].report.samples.push(entries[1].report.samples[0]),
    (entries) => entries.reverse(),
    (entries) => {
      entries[0].report.status = 1
    },
    (entries) => {
      entries[0].report.samples[0].status = 'skipped'
    },
    (entries) => {
      entries[0].report.workers = 1
    },
    (entries) => {
      entries[0].report.attempt = '2'
    },
    (entries) => {
      entries[0].inventory = []
    },
  ]) {
    const copy = structuredClone(shards)
    corrupt(copy)
    assert.throws(() => merge(seal(copy), identity))
  }
  assert.equal(merge(seal(structuredClone(shards)), { ...identity, attempt: '2' }).attempt, '2')
  shards[0].report.artifact = 'bad'
  assert.throws(() => merge(shards, identity))
})

test('固定 PR 基线可达时复用浅历史，分叉或缺失时补齐两端', () => {
  const body = workflow.match(
    /Complete the PR history[^]*?run: \|\n([^]*?)\n      - (?:name|uses):/,
  )[1]
  const root = mkdtempSync(join(tmpdir(), 'fullstack-history-'))
  const head = 'a'.repeat(40)
  const base = 'b'.repeat(40)
  try {
    writeFileSync(
      join(root, 'git'),
      `#!/bin/bash
case "$1 $2" in
  'rev-parse HEAD') echo "$HEAD_SHA" ;;
  'merge-base --is-ancestor') test "$ANCESTOR" = true || test -f "$MARKER" ;;
  'rev-parse --is-shallow-repository') echo "$SHALLOW" ;;
  'fetch --no-tags') echo "$*"; test "$FETCH" = true || exit 1
    if [ "$3" = --deepen=128 ] && [ "$DEEPEN_SUFFICIENT" = true ]; then touch "$MARKER"; fi ;;
  "merge-base $BASE") test "$ANCESTOR" = true || test "$FETCH" = true ;;
  *) exit 1 ;;
esac
`,
      { mode: 0o755 },
    )
    for (const [ancestor, shallow, fetch, success, deepenSufficient = false] of [
      [true, true, false, true],
      [false, true, true, true, true],
      [false, true, true, true],
      [false, true, false, false],
      [false, false, true, true],
      [false, false, false, false],
    ]) {
      const marker = join(root, 'deepened')
      rmSync(marker, { force: true })
      const result = spawnSync('bash', ['-c', body], {
        env: {
          ...process.env,
          PATH: root + ':' + process.env.PATH,
          HEAD_SHA: head,
          BASE: base,
          ANCESTOR: String(ancestor),
          SHALLOW: String(shallow),
          FETCH: String(fetch),
          DEEPEN_SUFFICIENT: String(deepenSufficient),
          MARKER: marker,
        },
        encoding: 'utf8',
      })
      assert.equal(result.status === 0, success)
      assert.equal(
        result.stdout.trim(),
        ancestor
          ? ''
          : shallow
            ? [
                `fetch --no-tags --deepen=128 origin ${base} ${head}`,
                ...(fetch && !deepenSufficient
                  ? [`fetch --no-tags --unshallow origin ${base} ${head}`]
                  : []),
              ].join('\n')
            : `fetch --no-tags origin ${base}`,
      )
    }
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('真实浅仓库按需加深，超长历史与分叉仍完整恢复累计差异', () => {
  const body = workflow.match(
    /Complete the PR history[^]*?run: \|\n([^]*?)\n      - (?:name|uses):/,
  )[1]
  withPrHistoryFixtures(({ checkout, base, head }) => {
    const run = (overrides = {}) =>
      spawnSync('bash', ['-c', body], {
        cwd: checkout,
        env: { ...process.env, BASE: base, HEAD_SHA: head, ...overrides },
        encoding: 'utf8',
      })
    const result = run()
    assert.equal(result.status, 0, result.stderr)
    assert.notEqual(run({ HEAD_SHA: base }).status, 0)
    assert.notEqual(run({ BASE: 'invalid' }).status, 0)
    assert.notEqual(run({ BASE: 'f'.repeat(40) }).status, 0)
  })
})

test('Inbox 原生检查跟随实际文件归属，不再固定第1片', () => {
  assert(workflow.includes('SCENARIO_INBOX_CASES:'))
  // setup-bun-runtime 将 node 链接到 Bun，node 别名会把标准输入标记当作文件名。
  assert.doesNotMatch(workflow, /node --input-type=module - <</)
  assert(
    workflow.includes('const requirements = shardRequirements(plan, process.env.CI_BROWSER_SHARD)'),
  )
  assert(workflow.includes('inbox-cases=${requirements.inboxCases}'))
  assert(workflow.includes('if [ "$SCENARIO_INBOX_CASES" = true ]; then'))
})

test('仅首片发布 PG，BS2 与 BS3 分别由第 2、3 片执行并留证', () => {
  const action = readFileSync('.github/actions/postgres-cache/action.yml', 'utf8')
  assert.match(action, /key: postgres-v1-pr-\$\{\{ github.event.pull_request.number \}/)
  assert.doesNotMatch(action, /actions\/cache\/save/)
  assert.match(workflow, /PG_CACHE_WRITE: \$\{\{ matrix.shard == '1' \}\}/)
  assert.match(
    workflow,
    /if: matrix.shard == '1' && steps.prepare.outputs.postgres-cache-ready == 'true'/,
  )
  const expressions = [...workflow.matchAll(/SCENARIO_BS[23]: \$\{\{ (.+) \}\}/g)]
  assert.equal(expressions.length, 2)
  for (const [index, [, expression]] of expressions.entries()) {
    const owner = index === 0 ? '2' : '3'
    const enabled = new Function(
      'matrix',
      'inputs',
      'needs',
      `return (${expression.replace(/inputs\.([a-z]+(?:-[a-z]+)+)/g, (_, key) => `inputs['${key}']`)})`,
    )
    const artifact = workflow
      .split(`name: bs${index + 2}-`)[0]
      .split('uses: actions/upload-artifact@v7')
      .at(-1)
    assert.ok(
      artifact.includes(
        index === 0
          ? `matrix.shard == 'single' || matrix.shard == '2'`
          : `matrix.shard == 'single' || matrix.shard == (needs.layout.outputs.bs3 ||`,
      ),
    )
    assert.ok(artifact.includes('!inputs.load_only && !inputs.ssr_only'))
    assert.match(workflow, /name: Run browser scenarios\n\s+if: .*\(!inputs.load_only\)/)
    for (const count of [2, 3, 4]) {
      const owner = index === 0 ? '2' : String(Math.min(3, count))
      const needs = { layout: { outputs: { bs3: String(Math.min(3, count)) } } }
      for (const shard of ['1', '2', '3', '4', 'single']) {
        assert.equal(enabled({ shard }, {}, needs), [owner, 'single'].includes(shard) ? '1' : '0')
        assert.equal(enabled({ shard }, { ssr_only: true }, needs), '0')
        assert.equal(enabled({ shard }, { load_only: true }, needs), '0')
      }
    }
  }
})

test('文档快速路径要求四个分片都独立确认，任何缺失都进入正式汇总', () => {
  const outputs = [...workflow.matchAll(/docs-(\d): \$\{\{ (.+) \}\}/g)]
  assert.equal(outputs.length, 4)
  const conditions = workflow.match(/name: Reconcile the run[^]*?if: \$\{\{ (.+) \}\}/)[1]
  const reconcile = new Function(
    'needs',
    `return (${conditions.replaceAll(/docs-(\d)/g, 'docs$1')})`,
  )
  for (const values of [
    ['true', 'true', 'true', 'true'],
    ['false', 'true', 'true', 'true'],
    ['true', '', 'true', 'true'],
    ['true', 'true', undefined, 'true'],
    ['true', 'true', 'true', 'false'],
    ['true', 'true', 'true', undefined],
  ]) {
    const merged = {}
    for (const shard of ['1', '2', '3', '4']) {
      const steps = { docs: { outputs: { docsOnly: values[Number(shard) - 1] } } }
      for (const [, key, expression] of outputs) {
        const evaluate = new Function(
          'matrix',
          'steps',
          `return (${expression.replace('docs-only', 'docsOnly')})`,
        )
        const value = evaluate({ shard }, steps)
        // GitHub Actions 不设置空值输出。
        if (value) merged['docs' + key] = value
      }
    }
    assert.equal(
      reconcile({ scenarios: { outputs: merged } }),
      values.some((value) => value !== 'true'),
    )
  }
  assert.match(
    workflow,
    /RESULT: \$\{\{ needs.scenarios.result \}\}\n\s+run: test "\$RESULT" = success/,
  )
})

test('定时双调用的Load/SSR与统一E2E产物名称隔离', () => {
  for (const prefix of ['browser-plan', 'ci-browser-receipt', 'scenario-summary']) {
    const expression = workflow.match(new RegExp(`name: ${prefix}-\\$\\{\\{ (.+?) \\}\\}`))[1]
    const suffix = new Function('inputs', `return (${expression})`)
    assert.deepEqual(
      [suffix({}), suffix({ load_only: true }), suffix({ ssr_only: true })],
      ['e2e', 'load', 'ssr'],
    )
  }
})

// 编译产物和浏览器必须执行同一棵合成树，PR head 仍作为收据独立身份。
test('共享dev产物与browser计划和执行均绑定合成execution', () => {
  assert.match(workflow, /SCENARIO_HEAD: \$\{\{ github.sha \}\}/)
  assert.match(workflow, /HEAD_SHA: \$\{\{ github.sha \}\}/)
  assert.doesNotMatch(workflow, /ref: \$\{\{ github.event.pull_request.head.sha/)
  assert.match(workflow, /CI_HEAD: \$\{\{ github.event.pull_request.head.sha \|\| github.sha \}\}/)
  assert.match(workflow, /extra=\(--full --check e2e\)/)
})

test('Browser计划与执行并行前置并隔离concurrency scope', () => {
  assert.match(workflow, /group: scenarios-.*inputs.ci-scope/)
  assert.match(workflow, /ci-scope:\n\s+type: string\n\s+default: all/)
  assert.match(workflow, /stage: compile/)
  assert.match(workflow, /stage: template/)
  assert.match(workflow, /name: backend-database-dev/)
  assert.match(workflow, /inputs.browser-matrix/)
  assert.match(workflow, /SCENARIO_SEED_LEDGER:.*seed-operations/)
})
