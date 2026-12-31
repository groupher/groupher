import { createHash } from 'node:crypto'
import { constants } from 'node:fs'
import { lstat, open, readdir, realpath } from 'node:fs/promises'
import { join } from 'node:path'

import type {
  DependencyArchive,
  DependencyEdge,
  DependencyHistory,
} from '../shared/verification-dependencies'

const limit = 8 * 1024 * 1024
const hash = (value: string) => createHash('sha256').update(value).digest('hex')
const moduleName = /^(?:[A-Z][A-Za-z0-9_]*\.)*[A-Z][A-Za-z0-9_]*$/
const source = /^(?:lib|dev|test)\/(?:[a-z0-9_]+\/)*[a-z0-9_]+(?:\.[a-z0-9_]+)*\.exs?$/
const sensitive =
  /(?:password|secret|bearer|api_?key|private_?key|token_+value)_+[a-z0-9]+|[a-z0-9]{40}/i
const safe = (value: unknown, pattern: RegExp): value is string =>
  typeof value === 'string' && value.length <= 240 && pattern.test(value) && !sensitive.test(value)
const count = (n: unknown): n is number =>
  Number.isSafeInteger(n) && Number(n) >= 0 && Number(n) <= 100000
const files = (list: unknown): list is string[] =>
  Array.isArray(list) && list.every((item) => safe(item, source))
const types = ['compile', 'export', 'runtime'] as const

type Detail = NonNullable<DependencyHistory['detail']>
type Report = {
  binding?: { id: string; attempt: number; sources: string[] }
  archive: DependencyArchive
  scope: string
  detail?: Detail
}

function ranking(list: unknown) {
  if (!Array.isArray(list)) throw new Error()
  return list.flatMap((row) => {
    if (!safe(row?.module, moduleName) || !count(row.count)) return []
    return { module: row.module, count: row.count }
  })
}

function parse(raw: string, checkout: string, id: string): Report {
  const archiveData = JSON.parse(raw)
  const { version, snapshot, estimate, target, measurement } = archiveData
  if (
    version !== 1 ||
    archiveData.kind !== 'estimate' ||
    snapshot?.checkout !== checkout ||
    (target !== null && !safe(target, moduleName)) ||
    !['verified', 'unknown'].includes(snapshot.compile?.status) ||
    !['verified', 'unknown'].includes(snapshot.test?.status)
  )
    throw new Error()
  const compile = snapshot.compile.status === 'verified'
  const archive = {
    id,
    target,
    compile,
    tests: snapshot.test.status === 'verified',
    revision: /^[a-f0-9]{40}$/.test(snapshot.revision) ? snapshot.revision : null,
    dirty: typeof snapshot.dirty === 'boolean' ? snapshot.dirty : null,
    captured: /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/.test(snapshot.compile.utc)
      ? snapshot.compile.utc
      : null,
  }
  const scope = [snapshot.otp, snapshot.elixir, snapshot.filter, snapshot.index_scope]
  const report: Report = {
    archive,
    scope: scope.every((value) => typeof value === 'string' && value) ? JSON.stringify(scope) : '',
  }
  if (!compile) return report
  if (!Array.isArray(estimate?.edges) || !Array.isArray(estimate.scc_members)) throw new Error()
  const members = estimate.scc_members.flat()
  if (members.length !== estimate.modules) throw new Error()
  const modules = members.filter((name: unknown) => safe(name, moduleName))
  const edges: DependencyEdge[] = estimate.edges.flatMap((edge: DependencyEdge) => {
    if (
      !types.includes(edge?.type) ||
      !safe(edge.from, moduleName) ||
      !safe(edge.to, moduleName) ||
      !safe(edge.file, source)
    )
      return []
    return { from: edge.from, to: edge.to, file: edge.file, type: edge.type }
  })
  const direct = estimate.direct_file_rankings
  const detail: Detail = {
    modules: modules.sort(),
    hidden: members.length - modules.length + estimate.edges.length - edges.length,
    edges,
    rankings: {
      compile: ranking(direct.compile),
      export: ranking(direct.export),
      runtime: ranking(direct.runtime),
      recompiled: ranking(estimate.recompiled_file_ranking),
    },
    actual: null,
  }
  if (target) {
    const impact = estimate.impact
    if (
      impact?.module !== target ||
      !Array.isArray(impact.recompiled_files) ||
      impact.recompiled_files.length !== impact.recompiled_file_count
    )
      throw new Error()
    const tests = archive.tests ? impact.affected_tests : null

    detail.impact = {
      files: files(impact.recompiled_files) ? impact.recompiled_files : null,
      tests: files(tests) ? tests : null,
    }
    if (
      /^[0-9a-f-]{36}$/.test(measurement?.verificationId) &&
      count(measurement.attempt) &&
      files(measurement.actual)
    ) {
      detail.actual = measurement.actual
      if (files(impact.sources))
        report.binding = {
          id: measurement.verificationId,
          attempt: measurement.attempt,
          sources: impact.sources,
        }
    }
  }
  report.detail = detail
  return report
}

async function read(path: string, checkout: string, id: string) {
  const before = await lstat(path)
  if (!before.isFile() || before.nlink !== 1 || before.size > limit) throw new Error()
  const file = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK)
  try {
    const stat = await file.stat()
    if (stat.dev !== before.dev || stat.ino !== before.ino || stat.size !== before.size)
      throw new Error()
    const bytes = Buffer.alloc(stat.size)
    const { bytesRead } = await file.read(bytes, 0, bytes.length, 0)
    if (bytesRead !== bytes.length || (await file.stat()).mtimeMs !== stat.mtimeMs)
      throw new Error()
    return parse(bytes.toString(), checkout, id)
  } finally {
    await file.close()
  }
}

function changes<T>(before: T[], after: T[]) {
  const left = new Set(before.map((row) => JSON.stringify(row)))
  const right = new Set(after.map((row) => JSON.stringify(row)))
  return {
    added: after.filter((row) => !left.has(JSON.stringify(row))),
    removed: before.filter((row) => !right.has(JSON.stringify(row))),
  }
}

function compare(before: Report, after: Report) {
  const left = before.detail
  const right = after.detail
  if (
    !left ||
    !right ||
    left.hidden ||
    right.hidden ||
    !before.scope ||
    before.scope !== after.scope ||
    before.archive.target !== after.archive.target
  )
    return null
  return {
    edges: changes(left.edges, right.edges),
    files:
      left.impact?.files && right.impact?.files
        ? changes(left.impact.files, right.impact.files)
        : undefined,
    tests:
      left.impact?.tests && right.impact?.tests
        ? changes(left.impact.tests, right.impact.tests)
        : undefined,
  }
}

/** 只读当前工作树的依赖归档，按报告标识、模块和基准报告查看历史差异。 */
export async function verificationDependencies(
  root: string,
  query: Record<string, string>,
): Promise<DependencyHistory> {
  const result: DependencyHistory = { archives: [], unavailable: 0 }
  const reports = await archives(root, result)
  result.archives = reports.map((report) => report.archive)
  const current = query.id ? reports.find((report) => report.archive.id === query.id) : reports[0]
  if (!current?.detail) return result
  const matches = (edge: DependencyEdge) =>
    !query.module || edge.from === query.module || edge.to === query.module
  const baseline = reports.find((report) => report.archive.id === query.baseline)
  const comparison = baseline ? compare(baseline, current) : null
  if (comparison) {
    comparison.edges.added = comparison.edges.added.filter(matches)
    comparison.edges.removed = comparison.edges.removed.filter(matches)
  }
  result.detail = {
    ...current.detail,
    edges: current.detail.edges.filter(matches),
    comparison: query.baseline ? comparison : undefined,
  }
  return result
}

async function archives(root: string, result: { unavailable: number }) {
  const reports: Report[] = []
  try {
    const checkout = await realpath(root)
    const dir = join(checkout, '.playwright', 'verification-dependencies')
    if ((await realpath(dir)) !== dir) throw new Error()
    const names = (await readdir(dir))
      .filter((name) => name.endsWith('.json'))
      .sort()
      .reverse()
    const origin = hash(join(checkout, 'backend/api'))
    for (const name of names.slice(0, 16)) {
      try {
        if (!/^[a-zA-Z0-9_.-]+\.json$/.test(name)) throw new Error()
        reports.push(await read(join(dir, name), origin, hash(name)))
      } catch {
        result.unavailable++
      }
    }
    result.unavailable += Math.max(0, names.length - 16)
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== 'ENOENT') result.unavailable++
  }
  reports.sort((a, b) => (b.archive.captured ?? '').localeCompare(a.archive.captured ?? ''))

  return reports
}

/** 静态估算仅关联同一工作树、尝试、提交及完整实编集合，不从图推断实际测试。 */
export async function matchedEstimate(
  root: string,
  detail: import('../shared/verification.ts').VerificationDetail,
  pathDigest?: string,
) {
  const { bind, state, timeline, runners } = detail.snapshot
  if (
    state !== 'finished' ||
    !timeline?.compiled ||
    runners.find((r) => r.runner === 'compile')?.verdict !== 'passed'
  )
    return null
  const actual = [...timeline.compiled].sort()
  const reports = await archives(root, { unavailable: 0 })
  const matches = reports.filter((r) => {
    if (
      !r.binding ||
      r.binding.id !== bind.verificationId ||
      r.binding.attempt !== bind.attempt ||
      r.archive.revision !== bind.candidateCommit ||
      !r.detail?.impact?.files ||
      !r.detail.actual ||
      (pathDigest && !r.binding.sources.some((path) => hash('backend/api/' + path) === pathDigest))
    )
      return false
    const keys = r.detail.actual.map((path) => hash(JSON.stringify(path))).sort()
    return keys.length === actual.length && keys.every((key, i) => key === actual[i])
  })
  if (matches.length !== 1) return null
  const record = matches[0].detail!.impact!
  return {
    source: 'static-estimate',
    files: record.files!.length,
    tests: record.tests?.length ?? null,
  }
}
