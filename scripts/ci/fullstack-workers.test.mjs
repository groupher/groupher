import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { merge, shardFiles } from '../../frontend/e2e/ci/browser-shards.mjs'
import { readFileSync, mkdtempSync, mkdirSync, writeFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { spawnSync } from 'node:child_process'
import test from 'node:test'

const workflow = readFileSync('.github/workflows/e2e-scenarios.yml', 'utf8')
const expression = workflow.match(/SCENARIO_E2E_WORKERS: \$\{\{ (.+) \}\}/)[1]
// 此表达式只使用 GitHub 与 JavaScript 相同的布尔/属性运算。
const workers = new Function('github', 'inputs', `return (${expression})`)
for (const [event, inputs, expected] of [
  ['pull_request', {}, '2'],
  ['pull_request', { ssr_only: true }, '1'],
  ['pull_request', { load_only: true }, '1'],
  ['workflow_dispatch', { e2e_workers: '1' }, '1'],
  ['workflow_dispatch', { e2e_workers: '2' }, '2'],
  ['workflow_call', {}, '1'],
  ['push', {}, '1'],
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
  const expression = workflow.match(/shard: \$\{\{ fromJSON\((.+)\) \}\}/)[1]
  const shards = new Function('github', 'inputs', `return JSON.parse(${expression})`)
  assert.deepEqual(shards({ event_name: 'pull_request' }, {}), ['1', '2', '3', '4'])
  for (const event_name of ['pull_request', 'workflow_dispatch', 'workflow_call']) {
    for (const inputs of [{ ssr_only: true }, { load_only: true }]) {
      assert.deepEqual(shards({ event_name }, inputs), ['single'])
    }
    if (event_name !== 'pull_request') {
      assert.deepEqual(shards({ event_name }, {}), ['single'])
    }
  }
})

test('Docs marker 由第 2 片执行，默认第 3 片排除该文件', () => {
  const file = '**/workspace/docs-marker.live.spec.ts'
  assert.ok(!shardFiles('1').testMatch.includes(file))
  assert.ok(shardFiles('2').testMatch.includes(file))
  assert.ok(shardFiles('3').testIgnore.includes(file))
})

test('第 4 片独占四个完整文件，其他片不能重复执行', () => {
  const expected = [
    'community/post/regressions',
    'community/private-ticket',
    'community/post/detail-ssr',
    'community/post/comment-page',
  ].map((name) => '**/' + name + '.live.spec.ts')
  assert.deepEqual(shardFiles('4').testMatch, expected)
  for (const file of expected) {
    assert.ok(!shardFiles('1').testMatch.includes(file))
    assert.ok(!shardFiles('2').testMatch.includes(file))
    assert.ok(shardFiles('3').testIgnore.includes(file))
  }
  assert.throws(() => shardFiles('5'))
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
  const shards = inventory.map((sample) => ({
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
  shards[0].report.artifact = 'bad'
  assert.throws(() => merge(shards, identity))
})

test('固定 PR 基线可达时复用浅历史，分叉或缺失时补齐两端', () => {
  const body = workflow.match(/Complete the PR history[^]*?run: \|\n([^]*?)\n      - name:/)[1]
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
  const body = workflow.match(/Complete the PR history[^]*?run: \|\n([^]*?)\n      - name:/)[1]
  const root = mkdtempSync(join(tmpdir(), 'fullstack-history-real-'))
  const origin = join(root, 'origin')
  const git = (cwd, args, input) => {
    const result = spawnSync('git', args, { cwd, input, encoding: 'utf8' })
    assert.equal(result.status, 0, result.stderr)
    return result.stdout.trim()
  }
  try {
    mkdirSync(origin)
    git(origin, ['init', '--quiet', '--initial-branch=main'])
    let stream = ''
    for (let index = 1; index <= 400; index++) {
      stream += `commit refs/heads/main\nmark :${index}\ncommitter Test <test@example.com> ${index} +0000\ndata 6\nchange\n`
      if (index > 1) stream += `from :${index - 1}\n`
      stream += `M 100644 inline file\ndata ${String(index).length}\n${index}\n\n`
    }
    stream += 'commit refs/heads/diverged\ncommitter Test <test@example.com> 401 +0000\ndata 6\nbranch\nfrom :270\nM 100644 inline other\ndata 1\nx\n\n'
    git(origin, ['fast-import', '--quiet'], stream)
    const head = git(origin, ['rev-parse', 'main'])
    const cases = [
      ['near', 'main~129', true],
      ['deep', 'main~300', false],
      ['diverged', 'diverged', false],
    ]
    for (const [name, baseRef, remainsShallow] of cases) {
      const checkout = join(root, name)
      git(root, ['clone', '--quiet', '--depth=128', '--branch=main', `file://${origin}`, checkout])
      const base = git(origin, ['rev-parse', baseRef])
      const expected = git(origin, ['diff', `${base}...${head}`])
      const result = spawnSync('bash', ['-c', body], {
        cwd: checkout,
        env: { ...process.env, BASE: base, HEAD_SHA: head },
        encoding: 'utf8',
      })
      assert.equal(result.status, 0, result.stderr)
      assert.equal(git(checkout, ['rev-parse', '--is-shallow-repository']), String(remainsShallow))
      assert.equal(git(checkout, ['diff', `${base}...${head}`]), expected)
      assert.equal(git(checkout, ['rev-parse', 'HEAD']), head)
    }
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('Inbox 原生检查仅在第 1 片和手动单片执行', () => {
  const condition = workflow.match(/if \[ "\$SCENARIO_INBOX" = 1 \] && (.+); then/)[1]
  for (const shard of ['1', '2', '3', '4', '']) {
    const result = spawnSync('bash', ['-c', condition], {
      env: { ...process.env, SCENARIO_E2E_SHARD: shard },
    })
    assert.equal(result.status === 0, shard === '1' || shard === '')
  }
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
    const enabled = new Function('matrix', 'inputs', `return (${expression})`)
    const artifact = workflow
      .split(`name: bs${index + 2}-`)[0]
      .split('uses: actions/upload-artifact@v7')
      .at(-1)
    assert.ok(artifact.includes(`matrix.shard == 'single' || matrix.shard == '${owner}'`))
    assert.ok(artifact.includes('!inputs.load_only && !inputs.ssr_only'))
    assert.match(workflow, /name: Run browser scenarios\n\s+if: .*\(!inputs.load_only\)/)
    for (const shard of ['1', '2', '3', '4', 'single']) {
      assert.equal(enabled({ shard }, {}), [owner, 'single'].includes(shard) ? '1' : '0')
      assert.equal(enabled({ shard }, { ssr_only: true }), '0')
      assert.equal(enabled({ shard }, { load_only: true }), '0')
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
