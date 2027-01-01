import { execFileSync } from 'node:child_process'
import { readFileSync, rmSync, writeFileSync } from 'node:fs'
import path from 'node:path'
import { performance } from 'node:perf_hooks'

const read = (file) => JSON.parse(readFileSync(file, 'utf8'))
const git = (...args) => execFileSync('git', args, { encoding: 'utf8' }).trim()
const sha = /^[a-f0-9]{40}$/

// 仅在累计选择回退时取真实单文件测试提交。历史补丁与本次执行的源码版本分别记录。
function narrow(plan, vitest, directory, affectedFiles) {
  if (!sha.test(plan.base) || !sha.test(plan.versions.commit)) return null
  const tests = plan.changed.filter((file) => plan.files.includes(file))
  if (!tests.length) return null
  const revisions = git(
    '--literal-pathspecs',
    'log',
    '--no-merges',
    '--format=%H',
    '-n',
    '20',
    plan.base + '..HEAD',
    '--',
    ...tests,
  )
  for (const commit of revisions.split('\n').filter(Boolean)) {
    const base = git('rev-parse', commit + '^')
    const [status, file, end] = git(
      'diff',
      '--no-renames',
      '--name-status',
      '-z',
      base,
      commit,
    ).split('\0')
    if (status !== 'M' || end !== '' || !tests.includes(file)) continue
    if (git('rev-parse', commit + ':' + file) !== git('rev-parse', 'HEAD:' + file)) continue
    const output = path.join(directory, 'probe-native.json')
    if (vitest(['list', '--changed', base, '--filesOnly', '--json', output, file])) continue
    const native = read(output).map((row) => path.relative(process.cwd(), row.file))
    if (native.length === 1 && native[0] === file) {
      const selection = affectedFiles(plan.files, native, [file], true, true)
      if (selection.reason !== 'direct-test-probe-only') continue
      return {
        scope: 'historical-test-only',
        base,
        commit,
        changed: [file],
        ...selection,
        native,
        nativeScope: 'filtered-base-to-execution-head',
        blob: git('rev-parse', commit + ':' + file),
      }
    }
  }
  return null
}

/** 以正式计划为输入，额外执行独立 Vitest 进程，保留回退与真实执行边界。 */
export function probe(directory, vitest, execute, affectedFiles) {
  const start = performance.now()
  const plan = read(path.join(directory, 'plan.json'))
  if (git('rev-parse', 'HEAD') !== plan.versions.commit) throw new Error('TestGraph HEAD 漂移')
  // 额外验证只接受窄范围。正式分片与原生 affected 报告不受试验上限影响。
  const count = plan.affected.files.length
  const tooWide = count > 8 || count > plan.files.length / 4
  const selection =
    sha.test(plan.base) && count > 0 && !tooWide
      ? { scope: 'pr', base: plan.base, commit: plan.versions.commit, files: plan.affected.files }
      : narrow(plan, vitest, directory, affectedFiles)
  const evidence = {
    head: plan.versions.commit,
    base: plan.base,
    changed: plan.changed,
    affectedReason: plan.affected.reason,
    affectedCount: plan.affected.files.length,
    selection,
    preparationMs: Math.round(performance.now() - start),
    reason: selection
      ? null
      : sha.test(plan.base)
        ? tooWide
          ? 'wide-selection-no-verified-narrow-sample'
          : 'no-verified-narrow-sample'
        : 'missing-pr-base',
  }
  writeFileSync(path.join(directory, 'probe.json'), JSON.stringify(evidence))
  rmSync(path.join(directory, 'probe-native.json'), { force: true })
  if (!selection) return 0
  const result = path.join(directory, 'probe')
  try {
    return execute(selection.files, result).status
  } finally {
    // 原生 JSON 含断言文本、调用栈和本机路径，仅上传脱敏计数与身份摘要。
    rmSync(path.join(result, 'vitest.json'), { force: true })
    rmSync(path.join(result, 'module-timing.json'), { force: true })
  }
}

/** 将独立选测与同次正式全量逐文件核销。仅记录观察范围，保留全部原生义务。 */
export function reconcile(plan, records, evidence, selected) {
  const errors = []
  const full = records.flatMap((record) => record.results)
  const files = evidence.selection?.files ?? []
  if (
    evidence.head !== plan.versions.commit ||
    evidence.base !== plan.base ||
    JSON.stringify(evidence.changed) !== JSON.stringify(plan.changed) ||
    evidence.affectedReason !== plan.affected.reason ||
    evidence.affectedCount !== plan.affected.files.length
  ) {
    errors.push('TestGraph plan mismatch')
  }
  if (evidence.selection && !['pr', 'historical-test-only'].includes(evidence.selection.scope))
    errors.push('Unknown TestGraph scope')
  if (
    evidence.selection?.scope === 'historical-test-only' &&
    (files.length !== 1 ||
      !plan.changed.includes(files[0]) ||
      !plan.files.includes(files[0]) ||
      !sha.test(evidence.selection.base) ||
      !sha.test(evidence.selection.commit) ||
      evidence.selection.reason !== 'direct-test-probe-only' ||
      evidence.selection.nativeScope !== 'filtered-base-to-execution-head' ||
      JSON.stringify(evidence.selection.changed) !== JSON.stringify(files) ||
      JSON.stringify(evidence.selection.native) !== JSON.stringify(files))
  ) {
    errors.push('TestGraph historical selection mismatch')
  }
  if (
    evidence.selection?.scope === 'pr' &&
    JSON.stringify(files) !== JSON.stringify(plan.affected.files)
  ) {
    errors.push('TestGraph PR selection mismatch')
  }
  if (
    evidence.selection &&
    (!files.length || files.length >= plan.files.length || new Set(files).size !== files.length)
  ) {
    errors.push('TestGraph invalid selection')
  }
  if (evidence.selection && selected?.status !== 0)
    errors.push('TestGraph selected execution failed or unavailable')
  if (
    selected &&
    (selected.commit !== plan.versions.commit ||
      records.some((row) => row.commit !== selected.commit))
  ) {
    errors.push('TestGraph execution HEAD mismatch')
  }
  if (
    selected &&
    ['bun', 'platform', 'arch', 'cpuCount', 'workerCount'].some(
      (key) => plan.versions[key] !== selected.runtime?.[key],
    )
  ) {
    errors.push('TestGraph runtime mismatch')
  }
  const actual = selected?.results ?? []
  const compared = []
  for (const file of files) {
    const expected = full.find((row) => row.file === file)
    const matches = actual.filter((row) => row.file === file)
    compared.push({ file, full: expected?.cases ?? null, selected: matches[0]?.cases ?? null })
    if (
      !expected?.cases?.count ||
      !matches[0]?.cases?.count ||
      !expected.cases.digest ||
      matches.length !== 1 ||
      expected.status !== matches[0].status ||
      JSON.stringify(expected.cases) !== JSON.stringify(matches[0].cases)
    ) {
      errors.push('TestGraph execution mismatch: ' + file)
    }
  }
  if (selected && selected.tests?.total !== actual.reduce((n, row) => n + row.cases?.count, 0)) {
    errors.push('TestGraph case count mismatch')
  }
  if (actual.length !== files.length) errors.push('TestGraph unexpected execution count')
  return {
    ...evidence,
    fullExecutionMs: Math.max(...records.map((record) => record.durationMs)),
    fullAggregateMs: records.reduce((sum, record) => sum + record.durationMs, 0),
    selectedExecutionMs: selected?.durationMs ?? null,
    selectedTests: selected?.tests ?? null,
    compared,
    selectedFiles: actual.length,
    missedFailures: selected
      ? full
          .filter((row) => row.status === 'failed' && !files.includes(row.file))
          .map((row) => row.file)
      : null,
    errors,
  }
}
