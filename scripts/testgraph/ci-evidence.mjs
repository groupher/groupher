import { execFileSync } from 'node:child_process'
import { readFileSync, writeFileSync, realpathSync } from 'node:fs'
import { resolve } from 'node:path'
import { parseArgs } from 'node:util'
import { createHash } from 'node:crypto'
import { browserEvidence } from './browser-evidence.mjs'
import { scan, inventory, key } from './archive.mjs'
import { collect } from './daily.mjs'
import { buildShadow } from './auto-shadow.mjs'
import { digest } from '../scenarios/select.mjs'
import { digest as canonicalDigest } from '../verification/plan.mjs'

const { values } = parseArgs({
  options: Object.fromEntries(
    [
      'base',
      'head',
      'plan',
      'report',
      'out',
      'api',
      'discovery',
      'runtime',
      'runtime-exit',
      'shadow',
      'comparisons',
      'browser-discovery',
    ].map((name) => [name, { type: 'string' }]),
  ),
})
for (const name of ['base', 'head', 'plan', 'report', 'out'])
  if (!values[name]) throw new Error('missing-option:' + name)
if (values.shadow && !values.discovery) throw new Error('shadow-requires-native-evidence')
const root = resolve('.')
const git = (...args) =>
  execFileSync('git', args, { cwd: root, encoding: 'utf8', maxBuffer: 96 * 1024 * 1024 })
const read = (path) => JSON.parse(readFileSync(path, 'utf8'))
const fail = (ok, message) => {
  if (!ok) throw new Error(message)
}
const head = git('rev-parse', `${values.head}^{commit}`).trim()
const base = git('rev-parse', `${values.base}^{commit}`).trim()
const checkoutHead = git('rev-parse', 'HEAD').trim()
// 冻结证据重放只读指定提交；新建静态分析仍要求活动checkout完全匹配。
if (!values.shadow) fail(checkoutHead === head, 'checkout-head-drift')
const paths = git('ls-tree', '-r', '--name-only', head).trim().split('\n')
// 一次读取固定提交中的 blob，避免协作期间未提交的 fixture/scenario 改动混入历史证据。
const names = paths.filter(
  (p) => /^(scenarios\/registry\/|backend\/api\/)/.test(p) || /\.(?:tsx?|m?js)$/.test(p),
)
const blobs = execFileSync('git', ['cat-file', '--batch'], {
  cwd: root,
  input: names.map((p) => `${head}:${p}\n`).join(''),
  maxBuffer: 96 * 1024 * 1024,
})
const all = {}
let offset = 0
for (const name of names) {
  const newline = blobs.indexOf(10, offset)
  const header = blobs.subarray(offset, newline).toString()
  fail(/^[a-f0-9]+ blob \d+$/.test(header), 'invalid-git-blob')
  const size = Number(header.split(' ').at(-1))
  all[name] = blobs.subarray(newline + 1, newline + 1 + size)
  offset = newline + size + 2
}
const sources = Object.fromEntries(
  Object.entries(all)
    .filter(([p]) => /\.(?:tsx?|m?js)$/.test(p))
    .map(([p, content]) => [p, content.toString()]),
)
const entries = names
  .filter((p) => /^scenarios\/registry\/.*\.json$/.test(p))
  .flatMap((p) => JSON.parse(all[p]).map((entry) => ({ ...entry, registry: p.split('/').at(-1) })))
const plan = read(values.plan),
  report = read(values.report)
fail(plan.candidate === head && plan.baseline === base, 'requested-version-drift')
fail(digest(entries) === plan.registry, 'registry-drift')
const { id: planId, ...planPayload } = plan
fail(digest(planPayload) === planId, 'plan-digest-drift')
const selector = digest(
  ['select.mjs', 'validate.mjs', 'registry.mjs', 'system.mjs', 'seed-run.ts'].map((file) =>
    digest(all['scripts/scenarios/' + file]),
  ),
)
fail(selector === plan.selector, 'selector-drift')
fail(
  selector ===
    digest(
      ['select.mjs', 'validate.mjs', 'registry.mjs', 'system.mjs', 'seed-run.ts'].map((file) =>
        digest(readFileSync(resolve(root, 'scripts/scenarios', file))),
      ),
    ),
  'executing-selector-drift',
)
const comparisons = [
  { name: '本次真实差异', base, head },
  ...(values.comparisons ? read(values.comparisons) : []),
]
fail(
  comparisons.every(
    (row) =>
      typeof row.name === 'string' && typeof row.base === 'string' && typeof row.head === 'string',
  ),
  'invalid-comparisons',
)
fail(values['browser-discovery'], 'missing-browser-discovery')
const browserDiscovery = read(values['browser-discovery'])
const commitRef = (ref) => {
  fail(!ref.startsWith('-'), 'invalid-comparison-ref')
  const sha = git('rev-parse', '--verify', '--end-of-options', `${ref}^{commit}`).trim()
  fail(/^[a-f0-9]{40}$/.test(sha), 'invalid-comparison-commit')
  return sha
}
const browser = comparisons.map((input) => {
  const comparison = { ...input, base: commitRef(input.base), head: commitRef(input.head) }
  const files = git('diff', '--no-renames', '--name-only', '-z', comparison.base, comparison.head)
    .split('\0')
    .filter(Boolean)
  return browserEvidence({
    plan,
    report,
    entries,
    files,
    sources,
    discovery: browserDiscovery,
    comparison: {
      ...comparison,
      warning: '历史差异在指定候选全量观测上重放，不是历史原生执行或实际选测提速',
    },
  })
})
let backend
if (values.discovery) {
  fail(
    values.api && values.runtime && ['0', '2'].includes(values['runtime-exit']),
    'missing-native-context',
  )
  const api = realpathSync(values.api),
    snapshot = scan(api)
  const sha = (content) => createHash('sha256').update(content).digest('hex')
  for (const [file, hash] of Object.entries(snapshot.files))
    fail(
      all['backend/api/' + file] && sha(all['backend/api/' + file]) === hash,
      'native-source-drift:' + file,
    )
  const discovered = collect(values.discovery, 0, true, api)
  inventory(discovered, snapshot.tests)
  const runtime = collect(values.runtime, Number(values['runtime-exit']), false, api)
  const known = new Set(discovered.map(key))
  fail(
    runtime.every((row) => known.has(key(row))),
    'runtime-outside-inventory',
  )
  const changed = git('diff', '--no-renames', '--name-only', '-z', base, head)
    .split('\0')
    .filter(Boolean)
  let shadow
  if (values.shadow) {
    const prior = read(values.shadow).backend
    fail(
      prior?.head === head && prior.base === base && prior.sourceDigest === snapshot.head,
      'prior-shadow-source-drift',
    )
    shadow = prior.shadow
    fail(
      shadow.head === snapshot.head &&
        shadow.workspace.candidateCommit === head &&
        shadow.workspace.baseCommit === base &&
        shadow.analysis.snapshotFilesDigest === canonicalDigest(snapshot.files) &&
        shadow.analysis.nativeInventoryDigest === canonicalDigest(snapshot.tests),
      'prior-shadow-binding-drift',
    )
    const tools = [
      'auto-shadow.mjs',
      'shadow-cache.mjs',
      'shadow-scope.mjs',
      'consumers.exs',
      'module_identity.exs',
      'dependency_edges.exs',
    ]
    fail(
      shadow.analysis.analyzerDigest ===
        canonicalDigest(
          Object.fromEntries(
            tools.map((name) => [
              name,
              sha(readFileSync(resolve(root, 'scripts/testgraph', name))),
            ]),
          ),
        ),
      'prior-analyzer-drift',
    )
  } else {
    const candidateSnapshot = scan(resolve(root, 'backend/api'))
    fail(digest(candidateSnapshot.files) === digest(snapshot.files), 'checkout-native-source-drift')
    shadow = buildShadow({
      root,
      api: resolve(root, 'backend/api'),
      snapshot: candidateSnapshot,
      changed,
      workspace: { baseCommit: base, candidateCommit: head, workspaceDigest: snapshot.head },
      version: 'ci-evidence-v1',
      id: 'ci-evidence-' + head.slice(0, 9),
      full: true,
      useCache: false,
    })
  }
  const runtimeFiles = [...new Set(runtime.map((row) => row.file))].sort()
  backend = {
    base,
    head,
    sourceDigest: snapshot.head,
    api,
    discoveryDigest: sha(readFileSync(values.discovery)),
    runtimeDigest: sha(readFileSync(values.runtime)),
    inventoryFiles: snapshot.tests.length,
    inventoryTests: discovered.length,
    inventoryStatuses: Object.fromEntries(
      [...new Set(discovered.map((r) => r.status))].map((status) => [
        status,
        discovered.filter((r) => r.status === status).length,
      ]),
    ),
    shadowEvidence: values.shadow
      ? { path: values.shadow, digest: sha(readFileSync(values.shadow)) }
      : null,
    runtimeFiles,
    runtimeTests: runtime.length,
    runtimeExit: Number(values['runtime-exit']),
    runtimeStatuses: Object.fromEntries(
      [...new Set(runtime.map((r) => r.status))].map((status) => [
        status,
        runtime.filter((r) => r.status === status).length,
      ]),
    ),
    dynamicCoverage: '仅本轮实际执行文件；未声称原生全量动态执行或跨进程依赖覆盖',
    shadow,
    unobservedSelectedFiles: shadow.files.filter((file) => !runtimeFiles.includes(file)),
    observedOutsideHint: runtimeFiles.filter((file) => !shadow.files.includes(file)),
    requiresFull: true,
  }
}
const result = {
  version: 1,
  collectorDigest: digest(
    ['ci-evidence.mjs', 'browser-evidence.mjs'].map((file) =>
      digest(readFileSync(resolve(root, 'scripts/testgraph', file))),
    ),
  ),
  rawInputDigests: Object.fromEntries(
    ['plan', 'report', 'comparisons', 'browser-discovery']
      .filter((name) => values[name])
      .map((name) => [name, createHash('sha256').update(readFileSync(values[name])).digest('hex')]),
  ),
  sourceMode: values.shadow ? 'frozen-evidence-replay' : 'live-checkout',
  checkoutHead,
  feedbackOnly: true,
  requiresFull: true,
  browser,
  backend: backend ?? null,
  formalGateChange: false,
  measuredWallClockSavingsMs: 0,
}
writeFileSync(values.out, JSON.stringify(result, null, 2) + '\n', { flag: 'wx' })
console.log(
  JSON.stringify(
    {
      output: values.out,
      backend: backend && {
        files: backend.inventoryFiles,
        tests: backend.inventoryTests,
        runtime: backend.runtimeTests,
        selected: backend.shadow.files.length,
        unknown: backend.shadow.unknown,
      },
      browser: browser.map((row) => ({
        name: row.comparison.name,
        full: row.native.fullCount,
        hints: row.shadow.hintKeys.length,
        unknown: row.shadow.unknownFiles.length,
        fallback: row.shadow.fallbackReasons,
      })),
    },
    null,
    2,
  ),
)
