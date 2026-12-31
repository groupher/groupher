import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { digest } from '../verification/plan.mjs'
import { key, normalize } from './archive.mjs'

export const collector = fileURLToPath(
  new URL('../resolver-precision/trace/run.exs', import.meta.url),
)
const targets = new Map(
  ['Widgets', 'AlertWall', 'Credentials'].map((name) => [
    'GroupherServerWeb.Resolvers.' + name,
    'lib/groupher_server_web/resolvers/' +
      name.replace(/[a-z][A-Z]/g, (s) => s[0] + '_' + s[1]).toLowerCase() +
      '.ex',
  ]),
)
export const collectorVersion = digest(
  [collector, join(collector, '../trace.exs')].map((path) => readFileSync(path, 'utf8')),
)
/** 检查当前输入是否包含全部登记 Resolver 源文件，仅判断采集前提。 */
export const available = (snapshot) => [...targets.values()].every((file) => snapshot.files[file])

// 只接受本批直接命中。子进程、共享服务和 setup_all 不能推定归属。
export const monitorModule = 'GroupherServer.Monitor.Findings.ApiQuery'

export const domainModules = Object.freeze({
  monitor: [monitorModule],
  messaging: ['DeliveryWindow', 'DeliverySchedule', 'DeliveryAttempt'].map(
    (name) => 'GroupherServer.Messaging.' + name,
  ),
  interactions: ['Projection.Query', 'Projection.AsyncRead', 'DefaultViewerState'].map(
    (name) => 'GroupherServer.CMS.Interactions.' + name,
  ),
})

/** 核对 Resolver 与可选三域的共同追踪报告，仅返回 Resolver 的可靠直接命中。 */
export function relations(report, rows, api, withMonitor = false, allDomains = false) {
  const modules = new Set(targets.keys())
  if (withMonitor) modules.add(monitorModule)
  if (allDomains) for (const module of Object.values(domainModules).flat()) modules.add(module)
  return confirmedCalls(report, rows, api, modules, targets)
}

/** 对账完整测试身份、安装目标和调用计数；归属不明或状态不符时拒绝命中证据。 */
export function confirmedCalls(report, rows, api, modules, selected) {
  const check = (ok) => {
    if (!ok) throw new Error('invalid-trace')
  }
  check(
    report.dropped === 0 &&
      report.unattributed === 0 &&
      report.unknown.length === 0 &&
      report.targets.length === modules.size &&
      [...modules].every((m) => report.targets.includes(m)) &&
      report.result.failures === 0 &&
      report.result.total === rows.length,
  )
  const expected = new Map(rows.map((row) => [key(row), row.status]))
  const installed = new Set(report.installed)
  const totals = new Map()
  const hints = new Map()
  function count(call) {
    const mfa = call.module + '.' + call.function + '/' + call.arity
    check(
      modules.has(call.module) &&
        installed.has(mfa) &&
        Number.isSafeInteger(call.count) &&
        call.count > 0,
    )
    totals.set(mfa, (totals.get(mfa) ?? 0) + call.count)
    return mfa
  }
  for (const test of [...report.tests, ...report.unexecuted]) {
    const id = key(normalize(test, api))
    check(expected.get(id) === test.status && expected.delete(id))
    const calls = new Set()
    for (const call of test.calls ?? []) {
      check(
        test.status === 'passed' &&
          call.kind === 'direct' &&
          ['test', 'setup'].includes(call.phase),
      )
      const mfa = count(call)
      if (selected.has(call.module) && !['module_info', '__info__'].includes(call.function))
        calls.add(mfa)
    }
    hints.set(id, [...calls].sort())
  }
  let ambiguous = 0
  for (const call of report.ambiguous_calls) {
    count(call)
    ambiguous += call.count
  }
  check(
    expected.size === 0 &&
      ambiguous === report.ambiguous &&
      digest(Object.fromEntries(totals)) === digest(report.counters) &&
      [...totals.values()].reduce((a, b) => a + b, 0) === report.call_count,
  )
  return hints
}

/** 从同文件摘要和完整身份仍匹配的历史关系中提取改动 Resolver 的正向排序提示。 */
export function relevant(rows, changed, snapshot, archive) {
  if (!archive) return []
  const sources = new Set(changed.map((file) => file.replace(/^backend\/api\//, '')))
  const modules = [...targets]
    .filter(([, file]) => sources.has(file))
    .map(([module]) => module + '.')
  if (!modules.length) return []
  const ids = new Set(rows.map(key))
  return archive.rows.filter(
    (row) =>
      archive.hashes[row.file] === snapshot.files[row.file] &&
      ids.has(key(row)) &&
      row.calls?.some((mfa) => modules.some((prefix) => mfa.startsWith(prefix))),
  )
}
