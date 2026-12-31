import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  statfsSync,
  readdirSync,
  lstatSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { performance } from 'node:perf_hooks'
import { readShadowCache, writeShadowCache } from './shadow-cache.mjs'
import { shadowScope, shadowMetrics } from './shadow-scope.mjs'
import { digest } from '../verification/plan.mjs'

const toolDir = fileURLToPath(new URL('.', import.meta.url))
const groups = {
  monitor: ['Monitor.Findings.ApiQuery'],
  messaging: [
    'Messaging.DeliveryWindow',
    'Messaging.DeliverySchedule',
    'Messaging.DeliveryAttempt',
  ],
  interactions: [
    'CMS.Interactions.Projection.Query',
    'CMS.Interactions.Projection.AsyncRead',
    'CMS.Interactions.DefaultViewerState',
  ],
}
const targets = Object.values(groups)
  .flat()
  .map((name) => `GroupherServer.${name}`)
const unique = (values) => [...new Set(values)].sort()
const sha = (value) => createHash('sha256').update(value).digest('hex')
const safe = (value) =>
  typeof value === 'string' &&
  value.length > 0 &&
  !value.startsWith('/') &&
  !value.includes('\\') &&
  !value.includes('\0') &&
  !value.split('/').some((s) => ['', '.', '..'].includes(s))
const fail = (condition, reason) => {
  if (!condition) throw new Error(reason)
}
const git = (root, ...args) =>
  execFileSync('git', args, {
    cwd: root,
    encoding: 'utf8',
    maxBuffer: 32 * 1024 * 1024,
    stdio: ['ignore', 'pipe', 'pipe'],
  })
function toolHash() {
  return digest(
    Object.fromEntries(
      [
        'auto-shadow.mjs',
        'shadow-cache.mjs',
        'shadow-scope.mjs',
        'consumers.exs',
        'module_identity.exs',
        'dependency_edges.exs',
      ].map((name) => [name, sha(readFileSync(join(toolDir, name)))]),
    ),
  )
}
function verifyInput(api, snapshot) {
  const canonical = realpathSync(api)
  const expected = Object.keys(snapshot.files)
    .filter((p) => /^(lib|test|dev)\//.test(p) && /\.exs?$/.test(p))
    .sort()
  const actual = []
  function visit(directory, relative) {
    for (const entry of readdirSync(directory, { withFileTypes: true })) {
      const path = join(directory, entry.name)
      const name = relative + '/' + entry.name
      fail(!entry.isSymbolicLink(), 'source-drift')
      if (entry.isDirectory()) visit(path, name)
      else if (/\.exs?$/.test(name)) actual.push(name)
    }
  }
  for (const top of ['lib', 'test', 'dev']) {
    try {
      visit(join(api, top), top)
    } catch (error) {
      if (error.code !== 'ENOENT') throw error
    }
  }
  fail(digest(actual.sort()) === digest(expected), 'source-drift')
  for (const [file, hash] of Object.entries(snapshot.files)) {
    if (!/^(lib|test|dev)\//.test(file) || !/\.exs?$/.test(file)) continue
    fail(safe(file), 'unsafe-snapshot-path')
    const path = join(api, file)
    fail(
      realpathSync(path) === join(canonical, file) && sha(readFileSync(path)) === hash,
      'source-drift',
    )
  }
}
function analyze(api) {
  const output = execFileSync('elixir', [join(toolDir, 'consumers.exs'), ...targets], {
    cwd: api,
    encoding: 'utf8',
    timeout: 55_000,
    maxBuffer: 32 * 1024 * 1024,
    env: { ...process.env, ERL_FLAGS: '+S 2:2' },
    stdio: ['ignore', 'pipe', 'pipe'],
  })
  const report = JSON.parse(output.trim())
  fail(
    report.results && targets.every((t) => report.results[t]?.target === t),
    'incomplete-static-analysis',
  )
  return report
}

function validateArchive(directory) {
  for (const entry of readdirSync(directory, { withFileTypes: true })) {
    const path = join(directory, entry.name)
    const stat = lstatSync(path)
    fail(stat.isDirectory() || stat.isFile(), 'unsafe-baseline-entry')
    if (stat.isDirectory()) validateArchive(path)
  }
}

function validReport(report) {
  return (
    !!report?.results &&
    targets.every((name) => {
      const row = report.results[name]
      return (
        row?.target === name &&
        row.feedbackOnly === true &&
        row.requiresFull === true &&
        row.verified === false &&
        Number.isSafeInteger(row.testFiles) &&
        row.testFiles > 0 &&
        !!row.consumers &&
        !Array.isArray(row.consumers) &&
        typeof row.consumers === 'object' &&
        Object.entries(row.consumers).every(
          ([file, paths]) =>
            safe(file) &&
            Array.isArray(paths) &&
            paths.length &&
            paths.every(
              (path) =>
                Array.isArray(path) &&
                path.length &&
                path.every((step) => typeof step === 'string' && step.length),
            ),
        )
      )
    })
  )
}

/** 绑定当前补丁和分析器，复用或构建三域新旧依赖提示；未知时保留原生安全范围。 */
export function buildShadow({
  root,
  api,
  snapshot,
  changed,
  workspace,
  version,
  id,
  full,
  deferPublish,
  useCache = true,
}) {
  const start = performance.now()
  const tests = unique((Array.isArray(snapshot?.tests) ? snapshot.tests : []).filter(safe))
  const result = {
    runId: id ?? null,
    head: snapshot?.head ?? null,
    version: version ?? null,
    workspace: Object.fromEntries(
      ['baseCommit', 'candidateCommit', 'workspaceDigest'].map((k) => [k, workspace?.[k] ?? null]),
    ),
    files: [],
    requiredFiles: [],
    directFiles: [],
    domains: {},
    reasons: [],
    unknown: [],
    scanMs: 0,
    feedbackOnly: true,
    requiresFull: true,
    analysis: {
      full: !!full,
      changedDigest: Array.isArray(changed) && changed.every(safe) ? digest(unique(changed)) : null,
      nativeInventoryDigest: digest(tests),
      analyzerDigest: null,
      baseline: workspace?.baseCommit ?? null,
    },
  }
  const { measure, times } = shadowMetrics()
  result.analysis.timings = times
  let temporary
  try {
    fail(Array.isArray(changed) && changed.every(safe), 'invalid-change-list')
    const scope = measure('scope', () => shadowScope({ changed, snapshot }))
    result.analysis.scope = scope
    if (!scope.scan && !changed.some((p) => p.startsWith('backend/api/'))) {
      result.reasons.push('no-api-input-change')
      result.unknown.push('no-api-change:not-scanned-no-coverage-claim')
      return result
    }
    fail(
      snapshot?.files && tests.length && tests.length === snapshot.tests.length,
      'missing-native-inventory',
    )
    fail(resolve(api) === join(resolve(root), 'backend/api'), 'api-root-mismatch')
    fail(
      workspace &&
        /^[a-f0-9]{40}$/.test(workspace.baseCommit ?? '') &&
        /^[a-f0-9]{40}$/.test(workspace.candidateCommit ?? ''),
      'missing-workspace-binding',
    )
    fail(
      git(root, 'rev-parse', 'HEAD').trim() === workspace.candidateCommit,
      'candidate-commit-drift',
    )
    result.analysis.analyzerDigest = toolHash()
    measure('verifyBefore', () => verifyInput(api, snapshot))
    const beforeRef = git(root, 'rev-parse', '--verify', `${workspace.baseCommit}^{commit}`).trim()
    fail(beforeRef === workspace.baseCommit, 'baseline-drift')
    const { analyzerDigest, changedDigest, nativeInventoryDigest } = result.analysis
    const snapshotFilesDigest = digest(snapshot.files)
    result.analysis.snapshotFilesDigest = snapshotFilesDigest
    const baseline = { api, version, analyzerDigest, baseCommit: beforeRef, targets }
    const current = {
      ...baseline,
      head: snapshot.head,
      workspaceDigest: workspace.workspaceDigest,
      candidateCommit: workspace.candidateCommit,
      snapshotFilesDigest,
      changedDigest,
      nativeInventoryDigest,
    }
    const enabled = useCache && !!version && !!snapshot.head && !!workspace.workspaceDigest
    const cache = (result.analysis.cache = {})
    const pending = []
    function resolveReport(kind, binding, produce) {
      let entry = { state: 'disabled', value: null }
      if (enabled) {
        try {
          entry = measure(kind + 'Read', () => readShadowCache(root, kind, binding))
        } catch {
          entry = { state: 'unavailable' }
        }
      }
      cache[kind] = entry.state
      if (entry.state === 'hit') {
        if (
          validReport(entry.value?.report) &&
          (kind !== 'baseline' || /^[a-f0-9]{64}$/.test(entry.value.archiveDigest))
        )
          return entry.value
        cache[kind] = 'invalid'
      }
      const value = produce()
      fail(validReport(value.report), 'incomplete-static-analysis')
      if (enabled) pending.push([kind, binding, value])
      return value
    }
    const old = resolveReport('baseline', baseline, () => {
      const archiveDigest = measure('archive', () => {
        const space = statfsSync(tmpdir())
        fail(space.bavail * space.bsize > 128 * 1024 * 1024, 'insufficient-static-scratch-space')
        temporary = mkdtempSync(join(tmpdir(), 'testgraph-shadow-'))
        const archive = execFileSync(
          'git',
          [
            'archive',
            '--format=tar',
            beforeRef,
            '--',
            'backend/api/lib',
            'backend/api/test',
            'backend/api/dev',
          ],
          { cwd: root, maxBuffer: 64 * 1024 * 1024, stdio: ['ignore', 'pipe', 'pipe'] },
        )
        execFileSync('tar', ['-xf', '-', '-C', temporary], {
          input: archive,
          stdio: ['pipe', 'pipe', 'pipe'],
        })
        validateArchive(temporary)
        return sha(archive)
      })
      return {
        archiveDigest,
        report: measure('baselineAnalyze', () => analyze(join(temporary, 'backend/api'))),
      }
    })
    result.analysis.baselineArchiveDigest = old.archiveDigest
    const before = old.report
    const after = resolveReport('current', current, () => ({
      report: measure('currentAnalyze', () => analyze(api)),
    })).report
    measure('contracts', () => {
      const known = new Set(tests)
      result.reasons.push(...scope.reasons)
      result.unknown.push(...scope.unknown)
      const changedTests = unique(
        changed
          .filter((p) => p.startsWith('backend/api/'))
          .map((p) => p.slice(12))
          .filter((p) => known.has(p)),
      )
      for (const [domain, names] of Object.entries(groups)) {
        const selected = names.map((name) => `GroupherServer.${name}`)
        const oldReports = Object.fromEntries(selected.map((t) => [t, before.results[t]]))
        const newReports = Object.fromEntries(selected.map((t) => [t, after.results[t]]))
        const consumers = [...Object.values(oldReports), ...Object.values(newReports)]
        const hits = unique(consumers.flatMap((r) => Object.keys(r.consumers ?? {})))
        for (const file of hits) fail(safe(file), 'unsafe-consumer-path')
        const missing = hits.filter((p) => !known.has(p))
        if (missing.length)
          result.unknown.push(`${domain}:old-or-unlisted-consumers:${missing.join(',')}`)
        const contracts = tests.filter((p) =>
          domain === 'monitor'
            ? p.includes('/monitor/')
            : domain === 'messaging'
              ? p.includes('/messaging/')
              : ['/cms/interactions/', '/cms/articles/', '/cms/gate/', '/accounts/'].some((part) =>
                  p.includes(part),
                ),
        )
        const files = unique([...hits.filter((p) => known.has(p)), ...changedTests])
        const requiredFiles = unique([...files, ...contracts])
        const directCallFiles = unique(
          consumers
            .flatMap((r) =>
              Object.entries(r.consumers ?? {})
                .filter(([, paths]) => paths.some((path) => path.length === 1))
                .map(([file]) => file),
            )
            .filter((p) => known.has(p)),
        )
        const directFiles = changedTests
        result.domains[domain] = {
          targets: selected,
          before: oldReports,
          after: newReports,
          rawFiles: files,
          files: requiredFiles,
          requiredFiles,
          directFiles,
          directCallFiles,
        }
        result.files.push(...requiredFiles)
        result.requiredFiles.push(...requiredFiles)
        result.directFiles.push(...directFiles)
        result.unknown.push(
          `${domain}:contract-completeness-unproven`,
          `${domain}:runtime-dispatch-unobserved`,
        )
      }
    })
    measure('verifyAfter', () => verifyInput(api, snapshot))
    fail(result.analysis.analyzerDigest === toolHash(), 'analyzer-drift')
    fail(
      git(root, 'rev-parse', 'HEAD').trim() === workspace.candidateCommit,
      'candidate-commit-drift',
    )
    for (const field of ['files', 'requiredFiles', 'directFiles'])
      result[field] = unique(result[field])
    result.reasons.push(
      'automatic-before-after-static-positive-union',
      'native-execution-obligations-unchanged',
    )
    if (pending.length) {
      // 只缓存静态解析，不复用候选、运行身份或签收结果。
      const publish = () =>
        Object.fromEntries(
          pending.map(([kind, binding, value]) => {
            try {
              return [kind, writeShadowCache(root, kind, binding, value)]
            } catch {
              return [kind, 'unavailable']
            }
          }),
        )
      if (deferPublish) deferPublish(publish)
      else measure('publish', publish)
    }
  } catch (error) {
    result.files = tests
    result.requiredFiles = tests
    result.directFiles = result.analysis.scope?.directFiles ?? []
    result.domains = {}
    const knownErrors = [
      'invalid-change-list',
      'missing-native-inventory',
      'api-root-mismatch',
      'missing-workspace-binding',
      'candidate-commit-drift',
      'unsafe-snapshot-path',
      'source-drift',
      'baseline-drift',
      'insufficient-static-scratch-space',
      'incomplete-static-analysis',
      'unsafe-consumer-path',
      'analyzer-drift',
      'unsafe-baseline-entry',
    ]
    result.unknown.push(
      knownErrors.includes(error.message) ? error.message : 'shadow-analysis-command-failed',
    )
    result.reasons.push('full-native-inventory-fallback')
  } finally {
    if (temporary) {
      try {
        rmSync(temporary, { recursive: true, force: true })
      } catch {
        result.unknown.push('static-scratch-cleanup-failed')
      }
    }
    result.scanMs = performance.now() - start
  }
  return result
}
