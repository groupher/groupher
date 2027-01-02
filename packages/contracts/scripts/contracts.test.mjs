import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  mkdtempSync,
  mkdirSync,
  copyFileSync,
  chmodSync,
  writeFileSync,
  readFileSync,
  rmSync,
  readdirSync,
  symlinkSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { test } from 'node:test'

import { validateRegistry, assertComplete, runContracts } from './contracts.mjs'
import { registry, repoRoot } from './registry.mjs'

function fixture() {
  const root = mkdtempSync(path.join(tmpdir(), 'groupher-contracts-'))
  const files = new Set(
    registry.flatMap((entry) => [
      ...entry.inputs,
      ...entry.outputs,
      ...(entry.generator ? [entry.generator] : []),
    ]),
  )
  for (const name of readdirSync(path.join(repoRoot, 'packages/contracts/scripts')))
    if (name.endsWith('.mjs')) files.add(`packages/contracts/scripts/${name}`)
  files.add('packages/contracts/package.json')
  for (const file of files) {
    mkdirSync(path.dirname(path.join(root, file)), { recursive: true })
    copyFileSync(path.join(repoRoot, file), path.join(root, file))
  }
  symlinkSync(path.join(repoRoot, 'node_modules'), path.join(root, 'node_modules'), 'dir')
  symlinkSync(
    path.join(repoRoot, 'backend/mcp/node_modules'),
    path.join(root, 'backend/mcp/node_modules'),
    'dir',
  )
  return { root, clean: () => rmSync(root, { recursive: true, force: true }) }
}
const snapshot = (root) => {
  const result = {}
  const visit = (directory) => {
    for (const entry of readdirSync(directory, { withFileTypes: true })) {
      const full = path.join(directory, entry.name)
      if (entry.isSymbolicLink()) continue
      if (entry.isDirectory()) visit(full)
      else if (entry.isFile())
        result[path.relative(root, full)] = readFileSync(full).toString('base64')
    }
  }
  visit(root)
  return result
}
const run = (root, ...args) =>
  spawnSync('bun', [path.join(root, 'packages/contracts/scripts/contracts.mjs'), ...args], {
    cwd: root,
    encoding: 'utf8',
  })

test('registry detects missing JSON, generator, duplicate keys and output ownership', () => {
  const f = fixture()
  try {
    validateRegistry(registry, f.root)
    for (const [file, message] of [
      ['packages/contracts/unregistered.json', /Unregistered business JSON/],
      ['packages/contracts/scripts/generate-unregistered-contract.mjs', /Unregistered generator/],
    ]) {
      writeFileSync(path.join(f.root, file), '{}')
      assert.throws(() => validateRegistry(registry, f.root), message)
      rmSync(path.join(f.root, file))
    }
    assert.throws(
      () => validateRegistry([...registry, registry[0]], f.root),
      /Duplicate or invalid contract name/,
    )
    const copy = structuredClone(registry)
    copy[1].outputs.push(copy[0].outputs[0])
    assert.throws(() => validateRegistry(copy, f.root), /Duplicate output/)
    rmSync(path.join(f.root, registry[0].inputs[0]))
    assert.throws(() => validateRegistry(registry, f.root), /Missing input:/)
  } finally {
    f.clean()
  }
})

test('selection validates global conflicts but only selected input and output existence', () => {
  const f = fixture()
  try {
    rmSync(path.join(f.root, registry[0].inputs[0]))
    validateRegistry(registry, f.root, [registry.find((entry) => entry.name === 'notice')], {
      outputs: true,
    })
    const copy = structuredClone(registry)
    copy[0].outputs.push(copy[1].outputs[0])
    assert.throws(() => validateRegistry(copy, f.root, [copy[7]]), /Duplicate output/)
    assert.notEqual(run(f.root, 'check', '--only', 'unknown').status, 0)
  } finally {
    f.clean()
  }
})

test('Notice checks reject stale Elixir, are read-only, and restore each missing output idempotently', () => {
  const f = fixture()
  const entry = registry.find((entry) => entry.name === 'notice')
  try {
    const ex = path.join(f.root, entry.outputs[1])
    writeFileSync(ex, readFileSync(ex, 'utf8') + '\n# stale\n')
    const before = snapshot(f.root),
      failure = run(f.root, 'check', '--only', 'notice')
    assert.notEqual(failure.status, 0)
    assert.match(failure.stdout + failure.stderr, /notice_contract.generated.ex/)
    assert.deepEqual(snapshot(f.root), before)
    assert.equal(run(f.root, 'generate', '--only', 'notice').status, 0)
    for (const output of entry.outputs) {
      rmSync(path.join(f.root, output))
      const before = snapshot(f.root),
        missing = run(f.root, 'check', '--only', 'notice')
      assert.notEqual(missing.status, 0)
      assert.match(missing.stderr, /Missing output/)
      assert.deepEqual(snapshot(f.root), before)
      assert.equal(run(f.root, 'generate', '--only', 'notice').status, 0)
    }
    const good = snapshot(f.root)
    assert.equal(run(f.root, 'check', '--only', 'notice').status, 0)
    assert.deepEqual(snapshot(f.root), good)
    assert.equal(run(f.root, 'generate', '--only', 'notice').status, 0)
    assert.deepEqual(snapshot(f.root), good)
  } finally {
    f.clean()
  }
})

test('complete summary rejects a missing Elixir success record', () => {
  const passed = registry.flatMap((entry) =>
    entry.checks.map((check) => `${entry.name}:${check.name}`),
  )
  assertComplete(registry, passed)
  assert.throws(
    () =>
      assertComplete(
        registry,
        passed.filter((id) => id !== 'public-cache:elixir'),
      ),
    /Missing checks: public-cache:elixir/,
  )
})

test(
  'every file-based generator output is recoverable, MCP drift is located, and generation is idempotent',
  { timeout: 120000 },
  () => {
    const f = fixture()
    try {
      for (const entry of registry.filter(
        (entry) => entry.generator && entry.name !== 'public-operations',
      )) {
        for (const output of entry.outputs) {
          const target = path.join(f.root, output)
          rmSync(target)
          const before = snapshot(f.root),
            missing = run(f.root, 'check', '--only', entry.name)
          assert.notEqual(missing.status, 0, output)
          assert.ok(missing.stderr.includes(output), missing.stderr)
          assert.deepEqual(snapshot(f.root), before)
          const generated = run(f.root, 'generate', '--only', entry.name)
          assert.equal(generated.status, 0, generated.stdout + generated.stderr)
          const restored = snapshot(f.root)
          assert.equal(run(f.root, 'check', '--only', entry.name).status, 0, output)
          assert.equal(run(f.root, 'generate', '--only', entry.name).status, 0, output)
          assert.deepEqual(snapshot(f.root), restored)
          if (entry.name === 'mcp-tools') {
            writeFileSync(target, '{}\n')
            const stale = snapshot(f.root),
              result = run(f.root, 'check', '--only', entry.name)
            assert.notEqual(result.status, 0)
            assert.ok((result.stdout + result.stderr).includes(output), result.stderr)
            assert.deepEqual(snapshot(f.root), stale)
            assert.equal(run(f.root, 'generate', '--only', entry.name).status, 0)
          }
        }
      }
    } finally {
      f.clean()
    }
  },
)

test('generation rejects symbolic-link outputs before writing', () => {
  const f = fixture()
  try {
    const target = path.join(f.root, 'packages/contracts/src/notice.generated.ts')
    const victim = path.join(f.root, 'victim.txt')
    writeFileSync(victim, 'preserve')
    rmSync(target)
    symlinkSync(victim, target)
    const result = run(f.root, 'generate', '--only', 'notice')
    assert.notEqual(result.status, 0)
    assert.match(result.stderr, /Output must be a regular file/)
    assert.equal(readFileSync(victim, 'utf8'), 'preserve')
  } finally {
    f.clean()
  }
})

test('freshness rejects custom commands before stale outputs can be repaired', () => {
  const f = fixture()
  try {
    const copy = structuredClone(registry)
    const notice = copy.find((entry) => entry.name === 'notice')
    const target = path.join(f.root, notice.outputs[1])
    writeFileSync(target, readFileSync(target, 'utf8') + '\n# stale\n')
    notice.checks[0].command = ['bun', notice.generator]
    const before = snapshot(f.root)
    assert.throws(
      () => runContracts(['check', '--only', 'notice'], copy, f.root),
      /Freshness command must be derived from generator: notice:freshness/,
    )
    assert.deepEqual(snapshot(f.root), before)
    delete notice.checks[0].command
    notice.checks[0].cwd = 'packages/contracts'
    assert.throws(
      () => validateRegistry(copy, f.root),
      /Freshness command must be derived from generator/,
    )
    delete notice.checks[0].cwd
    const result = run(f.root, 'check', '--only', 'notice')
    assert.notEqual(result.status, 0)
    assert.deepEqual(snapshot(f.root), before)
  } finally {
    f.clean()
  }
})

for (const existing of [true, false])
  test(`generation rejects symbolic-link output parents with ${existing ? 'existing' : 'missing'} targets`, () => {
    const f = fixture()
    const external = mkdtempSync(path.join(tmpdir(), 'groupher-contracts-external-'))
    try {
      const parent = path.join(f.root, 'backend/api/lib/groupher_server')
      mkdirSync(path.join(external, 'messaging'))
      if (existing)
        copyFileSync(
          path.join(parent, 'messaging/notice_contract.generated.ex'),
          path.join(external, 'messaging/notice_contract.generated.ex'),
        )
      writeFileSync(path.join(external, 'preserve.txt'), 'preserve')
      const before = snapshot(external)
      rmSync(parent, { recursive: true })
      symlinkSync(external, parent, 'dir')
      const result = run(f.root, 'generate', '--only', 'notice')
      assert.notEqual(result.status, 0)
      assert.match(
        result.stderr,
        /Output parent must not be a symbolic link: backend\/api\/lib\/groupher_server/,
      )
      assert.deepEqual(snapshot(external), before)
    } finally {
      f.clean()
      rmSync(external, { recursive: true, force: true })
    }
  })

for (const type of ['input', 'generator', 'output'])
  test(`missing ${type} reports the appropriate repair action`, () => {
    const f = fixture()
    try {
      const entry = registry.find((entry) => entry.name === 'notice')
      const file =
        type === 'input'
          ? entry.inputs[0]
          : type === 'generator'
            ? entry.generator
            : entry.outputs[0]
      rmSync(path.join(f.root, file))
      const before = snapshot(f.root)
      const result = run(f.root, 'check', '--only', 'notice')
      assert.notEqual(result.status, 0)
      assert.ok(result.stderr.includes(`Missing ${type}: ${file}`), result.stderr)
      if (type === 'output')
        assert.match(result.stderr, /repair: pnpm contracts:generate --only notice/)
      else {
        assert.match(result.stderr, /repair: restore the file or correct the registry/)
        assert.doesNotMatch(result.stderr, /contracts:generate/)
      }
      assert.deepEqual(snapshot(f.root), before)
    } finally {
      f.clean()
    }
  })

const jsonRun = (root, ...args) => {
  const result = run(root, ...args, '--json')
  return { ...result, document: JSON.parse(result.stdout) }
}

test('JSON report exposes stable planned contracts and checks without executing them', () => {
  const f = fixture()
  try {
    const before = snapshot(f.root)
    const { status, document } = jsonRun(f.root, 'report')
    assert.equal(status, 0)
    assert.equal(document.schemaVersion, 1)
    assert.equal(document.scope.type, 'full')
    assert.equal(document.state, 'planned')
    assert.equal(document.verdict, 'incomplete')
    assert.equal(document.freshness, 'unknown')
    assert.equal(document.summary.planned, 14)
    assert.equal(document.summary.notRun, 14)
    const notice = document.contracts.find((entry) => entry.id === 'notice')
    assert.equal(notice.kind, 'generated')
    assert.equal(notice.owner, 'Messaging')
    assert.equal(notice.checks[0].id, 'notice:freshness')
    assert.deepEqual(notice.checks[0].command, ['bun', notice.generator, '--check'])
    assert.equal(notice.checks[0].status, 'planned')
    assert.deepEqual(snapshot(f.root), before)
  } finally {
    f.clean()
  }
})

test('JSON check reports selected success and preserves the workspace', () => {
  const f = fixture()
  try {
    const before = snapshot(f.root)
    const { status, document } = jsonRun(f.root, 'check', '--only', 'notice')
    assert.equal(status, 0)
    assert.equal(document.exitCode, 0)
    assert.equal(document.scope.type, 'selected')
    assert.deepEqual(document.scope.contractIds, ['notice'])
    assert.deepEqual(document.scope.checkIds, ['notice:freshness'])
    assert.equal(document.verdict, 'passed')
    assert.equal(document.summary.passed, 1)
    assert.equal(document.contracts[0].checks[0].status, 'passed')
    assert.deepEqual(snapshot(f.root), before)
  } finally {
    f.clean()
  }
})

for (const type of ['input', 'generator', 'output'])
  test(`JSON check distinguishes missing ${type} and its repair`, () => {
    const f = fixture()
    try {
      const entry = registry.find((entry) => entry.name === 'notice')
      const file =
        type === 'input'
          ? entry.inputs[0]
          : type === 'generator'
            ? entry.generator
            : entry.outputs[0]
      rmSync(path.join(f.root, file))
      const before = snapshot(f.root)
      const { status, document } = jsonRun(f.root, 'check', '--only', 'notice')
      assert.equal(status, 1)
      assert.equal(document.verdict, 'incomplete')
      assert.equal(document.summary.blocked, 1)
      const task = document.contracts[0].checks[0]
      assert.equal(task.status, 'blocked')
      assert.equal(task.state, 'planned')
      assert.equal(task.reason.code, `missing_${type}`)
      assert.deepEqual(task.reason.files, [file])
      if (type === 'output')
        assert.equal(task.reason.repair.command, 'pnpm contracts:generate --only notice')
      else {
        assert.equal(task.reason.repair.command, undefined)
        assert.match(task.reason.repair.message, /restore the file or correct the registry/)
      }
      assert.deepEqual(snapshot(f.root), before)
    } finally {
      f.clean()
    }
  })

test('JSON check locates drift without repairing it', () => {
  const f = fixture()
  try {
    const file = 'backend/api/lib/groupher_server/messaging/notice_contract.generated.ex'
    writeFileSync(path.join(f.root, file), 'stale')
    const before = snapshot(f.root)
    const { status, document } = jsonRun(f.root, 'check', '--only', 'notice')
    assert.equal(status, 1)
    assert.equal(document.verdict, 'failed')
    assert.equal(document.summary.failed, 1)
    const task = document.contracts[0].checks[0]
    assert.equal(task.status, 'failed')
    assert.equal(task.reason.code, 'output_drift')
    assert.ok(task.reason.files.includes(file))
    assert.equal(task.reason.repair.command, 'pnpm contracts:generate --only notice')
    assert.deepEqual(snapshot(f.root), before)
  } finally {
    f.clean()
  }
})

function runWithCacheCommand(root, args, command) {
  const script = `import { runContracts } from ${JSON.stringify(path.join(root, 'packages/contracts/scripts/contracts.mjs'))}; import { registry } from ${JSON.stringify(path.join(root, 'packages/contracts/scripts/registry.mjs'))}; const entries = structuredClone(registry); entries.find((entry) => entry.name === 'public-cache').checks.forEach((check) => { check.command = ${JSON.stringify(command)}; delete check.cwd; delete check.failureSignals }); const result = runContracts(${JSON.stringify(args)}, entries, ${JSON.stringify(root)}); if (result) process.exitCode = result.exitCode`
  const result = spawnSync(process.execPath, ['--input-type=module', '--eval', script], {
    cwd: root,
    encoding: 'utf8',
  })
  return args.includes('--json') ? { ...result, document: JSON.parse(result.stdout) } : result
}
const jsonWithCacheCommand = (root, command) =>
  runWithCacheCommand(root, ['check', '--json', '--only', 'public-cache'], command)

test('JSON check distinguishes unavailable environments and captures child logs on failure', () => {
  const f = fixture()
  try {
    const before = snapshot(f.root)
    const unavailable = jsonWithCacheCommand(f.root, [
      'groupher-contracts-unavailable-test-executable',
    ])
    assert.equal(unavailable.status, 1)
    assert.equal(unavailable.document.verdict, 'incomplete')
    assert.equal(unavailable.document.summary.blocked, 3)
    for (const task of unavailable.document.contracts[0].checks) {
      assert.equal(task.status, 'blocked')
      assert.equal(task.reason.code, 'environment_unavailable')
      assert.equal(task.reason.repair.command, 'pnpm contracts:check --only public-cache')
    }
    const failure = jsonWithCacheCommand(f.root, [
      process.execPath,
      '-e',
      'console.log("child stdout"); console.error("child stderr"); process.exit(7)',
    ])
    assert.equal(failure.status, 1)
    assert.equal(failure.document.verdict, 'failed')
    assert.equal(failure.document.summary.failed, 3)
    for (const task of failure.document.contracts[0].checks) {
      assert.equal(task.reason.code, 'check_failed')
      assert.match(task.reason.message, /child stdout/)
      assert.match(task.reason.message, /child stderr/)
    }
    assert.deepEqual(snapshot(f.root), before)
  } finally {
    f.clean()
  }
})

for (const mode of ['check', 'report'])
  test(`JSON ${mode} rejects unknown selections and malformed options`, () => {
    const f = fixture()
    try {
      const unknown = jsonRun(f.root, mode, '--only', 'notice:unknown')
      assert.equal(unknown.status, 1)
      assert.equal(unknown.document.verdict, 'failed')
      assert.equal(unknown.document.issues[0].code, 'unknown_selection')
      assert.deepEqual(unknown.document.contracts, [])
      const invalid = jsonRun(f.root, mode, '--invalid')
      assert.equal(invalid.status, 1)
      assert.equal(invalid.document.issues[0].code, 'invalid_arguments')
    } finally {
      f.clean()
    }
  })

test('JSON check returns a parseable structural failure and leaves checks unexecuted', () => {
  const f = fixture()
  try {
    writeFileSync(path.join(f.root, 'packages/contracts/unregistered.json'), '{}')
    const before = snapshot(f.root)
    const { status, document } = jsonRun(f.root, 'check', '--only', 'notice')
    assert.equal(status, 1)
    assert.equal(document.issues[0].code, 'invalid_registry')
    assert.deepEqual(document.issues[0].files, ['packages/contracts/unregistered.json'])
    assert.equal(document.summary.notRun, 1)
    assert.equal(document.contracts[0].checks[0].status, 'planned')
    assert.deepEqual(snapshot(f.root), before)
  } finally {
    f.clean()
  }
})

test('real non-silent pnpm entries emit a single JSON document and retain text defaults', () => {
  for (const mode of ['report', 'check']) {
    const result = spawnSync('pnpm', [`contracts:${mode}`, '--json', '--only', 'notice'], {
      cwd: repoRoot,
      encoding: 'utf8',
    })
    assert.equal(result.status, 0, result.stderr)
    const document = JSON.parse(result.stdout)
    assert.equal(document.mode, mode)
    assert.equal(document.scope.type, 'selected')
    assert.equal(document.verdict, mode === 'report' ? 'incomplete' : 'passed')
    const text = spawnSync('pnpm', [`contracts:${mode}`, '--only', 'notice'], {
      cwd: repoRoot,
      encoding: 'utf8',
    })
    assert.equal(text.status, 0, text.stderr)
    assert.match(text.stdout, mode === 'report' ? /notice: generated/ : /PASS notice:freshness/)
    assert.throws(() => JSON.parse(text.stdout))
  }
})

for (const [label, message] of [
  ['formatter warning', 'The pnpm setting has changed.\nformatter exited unsuccessfully'],
  ['assertion mentioning ENOENT', 'AssertionError: expected ENOENT but received another value'],
  ['invalid declaration', 'Invalid Article thread declaration'],
  ['generator exception', 'TypeError: cannot read properties of undefined'],
  ['ordinary failure', 'contract check failed'],
  [
    'failure carrying stale regeneration advice',
    'Invalid Article thread declaration\nRun pnpm contracts:generate --only notice',
  ],
])
  test(`text and JSON classify ${label} as check_failed without regeneration advice`, () => {
    const f = fixture()
    try {
      const notice = registry.find((entry) => entry.name === 'notice')
      writeFileSync(
        path.join(f.root, notice.generator),
        `console.error(${JSON.stringify(message)}); process.exit(1)`,
      )
      const before = snapshot(f.root)
      const text = run(f.root, 'check', '--only', 'notice')
      const json = jsonRun(f.root, 'check', '--only', 'notice')
      assert.equal(text.status, 1)
      assert.equal(json.status, text.status)
      const task = json.document.contracts[0].checks[0]
      assert.equal(task.status, 'failed')
      assert.equal(task.reason.code, 'check_failed')
      assert.match(
        task.reason.message,
        new RegExp(
          message
            .split('\n')
            .at(0)
            .replace(/[.*+?^${}()|[\]\\]/g, '\\$&'),
        ),
      )
      assert.equal(json.document.summary.failed, 1)
      assert.equal(json.document.summary.blocked, 0)
      assert.doesNotMatch(JSON.stringify(task.reason), /contracts:generate/)
      assert.doesNotMatch(text.stdout + text.stderr, /contracts:generate/)
      assert.deepEqual(snapshot(f.root), before)
    } finally {
      f.clean()
    }
  })

for (const [exitCode, code, status, verdict] of [
  [10, 'output_drift', 'failed', 'failed'],
  [11, 'environment_unavailable', 'blocked', 'incomplete'],
])
  test(`text and JSON use exit ${exitCode} for ${code} independently of diagnostics text`, () => {
    const f = fixture()
    try {
      const notice = registry.find((entry) => entry.name === 'notice')
      writeFileSync(
        path.join(f.root, notice.generator),
        `console.error('opaque diagnostic'); process.exit(${exitCode})`,
      )
      const before = snapshot(f.root)
      const text = run(f.root, 'check', '--only', 'notice')
      const json = jsonRun(f.root, 'check', '--only', 'notice')
      assert.equal(text.status, 1)
      assert.equal(json.status, text.status)
      const task = json.document.contracts[0].checks[0]
      assert.equal(task.status, status)
      assert.equal(task.reason.code, code)
      assert.equal(json.document.verdict, verdict)
      if (code === 'output_drift') {
        assert.equal(task.reason.repair.command, 'pnpm contracts:generate --only notice')
        assert.match(text.stdout + text.stderr, /contracts:generate --only notice/)
      } else {
        assert.doesNotMatch(JSON.stringify(task.reason), /contracts:generate/)
        assert.doesNotMatch(text.stdout + text.stderr, /contracts:generate/)
      }
      assert.deepEqual(snapshot(f.root), before)
    } finally {
      f.clean()
    }
  })

test('text and JSON classify a genuinely missing executable as a blocked environment', () => {
  const f = fixture()
  try {
    const before = snapshot(f.root)
    const command = ['groupher-contracts-nonexistent-command-review']
    const text = runWithCacheCommand(f.root, ['check', '--only', 'public-cache'], command)
    const json = jsonWithCacheCommand(f.root, command)
    assert.equal(text.status, 1)
    assert.equal(json.status, text.status)
    assert.equal(json.document.summary.blocked, 3)
    assert.equal(json.document.verdict, 'incomplete')
    for (const task of json.document.contracts[0].checks) {
      assert.equal(task.status, 'blocked')
      assert.equal(task.reason.code, 'environment_unavailable')
      assert.doesNotMatch(JSON.stringify(task.reason), /contracts:generate/)
    }
    assert.doesNotMatch(text.stdout + text.stderr, /contracts:generate/)
    assert.deepEqual(snapshot(f.root), before)
  } finally {
    f.clean()
  }
})

for (const type of ['input', 'generator', 'output'])
  test(`text and JSON block missing ${type} per entry and continue independent checks`, () => {
    const f = fixture()
    try {
      const auth = registry.find((entry) => entry.name === 'auth')
      const file =
        type === 'input' ? auth.inputs[0] : type === 'generator' ? auth.generator : auth.outputs[0]
      rmSync(path.join(f.root, file))
      const before = snapshot(f.root)
      const text = run(f.root, 'check', '--kind', 'generated')
      const json = jsonRun(f.root, 'check', '--kind', 'generated')
      assert.equal(text.status, 1)
      assert.equal(json.status, text.status)
      assert.equal(json.document.scope.type, 'selected')
      assert.deepEqual(
        json.document.scope.contractIds,
        registry.filter((entry) => entry.kind === 'generated').map((entry) => entry.name),
      )
      assert.equal(json.document.summary.planned, 8)
      assert.equal(json.document.summary.passed, 7)
      assert.equal(json.document.summary.blocked, 1)
      assert.equal(json.document.summary.failed, 0)
      assert.equal(json.document.verdict, 'incomplete')
      const authTask = json.document.contracts.find((entry) => entry.id === 'auth').checks[0]
      assert.equal(authTask.status, 'blocked')
      assert.equal(authTask.reason.code, `missing_${type}`)
      assert.equal(
        json.document.contracts.find((entry) => entry.id === 'notice').checks[0].status,
        'passed',
      )
      assert.match(text.stdout, /PASS notice:freshness/)
      assert.match(text.stdout + text.stderr, /auth:freshness/)
      if (type === 'output') {
        assert.equal(authTask.reason.repair.command, 'pnpm contracts:generate --only auth')
        assert.match(text.stdout + text.stderr, /contracts:generate --only auth/)
      } else {
        assert.doesNotMatch(JSON.stringify(authTask.reason.repair), /contracts:generate/)
        assert.doesNotMatch(text.stdout + text.stderr, /contracts:generate/)
      }
      assert.deepEqual(snapshot(f.root), before)
    } finally {
      f.clean()
    }
  })

test('text and JSON share selected success, malformed options and unknown selection semantics', () => {
  const f = fixture()
  try {
    const before = snapshot(f.root)
    for (const args of [
      ['check', '--only', 'notice'],
      ['report', '--only', 'notice'],
      ['check', '--only', 'unknown'],
      ['check', '--invalid'],
      ['report', '--only'],
    ]) {
      const text = run(f.root, ...args)
      const json = jsonRun(f.root, ...args)
      assert.equal(text.status, json.status, args.join(' '))
      assert.equal(json.status, json.document.exitCode)
      if (args[2] === 'notice') {
        assert.equal(text.status, 0)
        assert.deepEqual(json.document.scope.contractIds, ['notice'])
        assert.deepEqual(json.document.scope.checkIds, ['notice:freshness'])
        assert.equal(json.document.verdict, args[0] === 'check' ? 'passed' : 'incomplete')
        assert.match(text.stdout, /notice/)
        assert.doesNotMatch(text.stdout, /auth:freshness/)
      } else {
        assert.equal(text.status, 1)
        assert.equal(json.document.verdict, 'failed')
        assert.doesNotMatch(text.stdout + text.stderr, /contracts:generate/)
      }
      assert.deepEqual(snapshot(f.root), before)
    }
  } finally {
    f.clean()
  }
})

test('generate validates every selected entry before writing any output', () => {
  const f = fixture()
  try {
    const auth = registry.find((entry) => entry.name === 'auth')
    const notice = registry.find((entry) => entry.name === 'notice')
    writeFileSync(path.join(f.root, auth.outputs[0]), 'stale output must remain untouched')
    rmSync(path.join(f.root, notice.inputs[0]))
    const before = snapshot(f.root)
    const result = run(f.root, 'generate', '--kind', 'generated')
    assert.equal(result.status, 1)
    assert.match(result.stdout + result.stderr, /Missing input/)
    assert.deepEqual(snapshot(f.root), before)
  } finally {
    f.clean()
  }
})

for (const formatterExit of [10, 11])
  test(`formatter exit ${formatterExit} with a changed-setting warning cannot impersonate a contract signal`, () => {
    const f = fixture()
    try {
      const bin = path.join(f.root, 'test-bin')
      mkdirSync(bin)
      const executable = path.join(bin, 'pnpm')
      writeFileSync(
        executable,
        `#!/bin/sh\nprintf '%s\n' 'The pnpm setting has changed; formatter failed' >&2\nexit ${formatterExit}\n`,
      )
      chmodSync(executable, 0o755)
      const options = {
        cwd: f.root,
        encoding: 'utf8',
        env: { ...process.env, PATH: bin + path.delimiter + process.env.PATH },
      }
      const before = snapshot(f.root)
      const cli = path.join(f.root, 'packages/contracts/scripts/contracts.mjs')
      const text = spawnSync('bun', [cli, 'check', '--only', 'gate'], options)
      const json = spawnSync('bun', [cli, 'check', '--only', 'gate', '--json'], options)
      assert.equal(text.status, 1)
      assert.equal(json.status, 1)
      const document = JSON.parse(json.stdout)
      const task = document.contracts[0].checks[0]
      assert.equal(task.status, 'failed')
      assert.equal(task.reason.code, 'check_failed')
      assert.match(task.reason.message, /formatter failed/)
      assert.doesNotMatch(JSON.stringify(task.reason), /contracts:generate/)
      assert.doesNotMatch(text.stdout + text.stderr, /contracts:generate/)
      const mcp = spawnSync(
        'bun',
        [path.join(f.root, 'backend/mcp/test/generate-tools-contract.ts')],
        options,
      )
      assert.equal(mcp.status, 1, mcp.stdout + mcp.stderr)
      assert.deepEqual(snapshot(f.root), before)
    } finally {
      f.clean()
    }
  })

for (const childExit of [10, 11])
  test(`native validation exit ${childExit} is check_failed without an opted-in contract signal`, () => {
    const f = fixture()
    try {
      const before = snapshot(f.root)
      const command = [
        process.execPath,
        '-e',
        `console.error('native validation failed'); process.exit(${childExit})`,
      ]
      const text = runWithCacheCommand(f.root, ['check', '--only', 'public-cache'], command)
      const json = jsonWithCacheCommand(f.root, command)
      assert.equal(text.status, 1)
      assert.equal(json.status, text.status)
      assert.equal(json.document.verdict, 'failed')
      assert.equal(json.document.summary.failed, 3)
      assert.equal(json.document.summary.blocked, 0)
      for (const task of json.document.contracts[0].checks) {
        assert.equal(task.status, 'failed')
        assert.equal(task.reason.code, 'check_failed')
        assert.doesNotMatch(JSON.stringify(task.reason), /contracts:generate/)
      }
      assert.doesNotMatch(text.stdout + text.stderr, /contracts:generate/)
      assert.deepEqual(snapshot(f.root), before)
    } finally {
      f.clean()
    }
  })

test('public operation snapshots precede the MCP projection and require signature review', () => {
  const entries = structuredClone(registry)
  const ops = entries.find((entry) => entry.name === 'public-operations')
  const mcp = entries.find((entry) => entry.name === 'mcp-tools')
  assert.throws(() => validateRegistry(entries.toReversed(), repoRoot), /before the MCP catalog/)
  mcp.inputs.push(ops.outputs.at(-1))
  assert.throws(() => validateRegistry(entries, repoRoot), /ownership conflict/)
  mcp.inputs.pop()
  ops.checks.pop()
  assert.throws(() => validateRegistry(entries, repoRoot), /public-operations:review/)
})

test('default public signature report and explicit baseline comparison retain their output', () => {
  for (const args of [[], ['docs/migrations/evidence/public-contract-v2.1-reviewed.json']]) {
    const actual = run(repoRoot, 'report', ...args)
    const original = spawnSync(
      'bun',
      ['packages/contracts/scripts/report-public-contract.mjs', ...args],
      { cwd: repoRoot, encoding: 'utf8' },
    )
    assert.equal(actual.status, 0, actual.stderr)
    assert.equal(original.status, 0, original.stderr)
    assert.deepEqual(JSON.parse(actual.stdout), JSON.parse(original.stdout))
  }
})

test('missing Phoenix bootstrap is blocked before generation and never suggests regeneration', () => {
  const f = fixture()
  try {
    const file = 'backend/api/priv/monitor_operations.generated.json'
    rmSync(path.join(f.root, file))
    const before = snapshot(f.root)
    const { status, document } = jsonRun(f.root, 'check', '--only', 'public-operations')
    assert.equal(status, 1)
    const task = document.contracts[0].checks[0]
    assert.equal(task.status, 'blocked')
    assert.equal(task.reason.code, 'missing_bootstrap_snapshot')
    assert.deepEqual(task.reason.files, [file])
    assert.equal(task.reason.repair.command, undefined)
    const generate = run(f.root, 'generate')
    assert.equal(generate.status, 1)
    assert.match(generate.stderr, /Restore the reviewed monitor snapshot/)
    assert.doesNotMatch(generate.stderr, /contracts:generate/)
    assert.deepEqual(snapshot(f.root), before)
  } finally {
    f.clean()
  }
})

test('Mix comparison exit 10 signals drift while compile errors remain check failures', () => {
  const f = fixture()
  try {
    const bin = path.join(f.root, 'bin')
    mkdirSync(bin)
    for (const status of [10, 1]) {
      writeFileSync(path.join(bin, 'mix'), `#!/bin/sh\nexit ${status}\n`, { mode: 0o755 })
      const result = spawnSync(
        'bun',
        [
          'packages/contracts/scripts/contracts.mjs',
          'check',
          '--only',
          'public-operations',
          '--json',
        ],
        {
          cwd: f.root,
          encoding: 'utf8',
          env: { ...process.env, PATH: bin + path.delimiter + process.env.PATH },
        },
      )
      const task = JSON.parse(result.stdout).contracts[0].checks[0]
      assert.equal(task.reason.code, status === 10 ? 'output_drift' : 'check_failed')
      assert.equal(task.reason.repair.command.includes('contracts:generate'), status === 10)
    }
  } finally {
    f.clean()
  }
})
