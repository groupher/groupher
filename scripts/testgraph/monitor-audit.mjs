import { matchesMethod } from './domains.mjs'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { digest } from '../verification/plan.mjs'
import { key, inventory } from './archive.mjs'
import {
  confirmedCalls,
  monitorModule,
  relations,
  domainModules,
  collectorVersion,
} from './relations.mjs'

export const monitorRunner = fileURLToPath(new URL('./monitor-run.exs', import.meta.url))
/** 为批次上下文、探针源码、采集器版本和域清单生成绑定摘要。 */
export function monitorBinding(context) {
  return digest({
    ...context,
    runner: readFileSync(monitorRunner, 'utf8'),
    collectorVersion,
    domainModules,
  })
}

// 归属追踪只能增加需要调查的文件，不替代全量身份核销。
/** 核对批次身份、工具和追踪归属，按域报告可靠正命中；未知或歧义不能签收。 */
export function checkMonitorBatch(
  data,
  binding,
  rows,
  api,
  withResolvers,
  tool,
  allDomains = false,
) {
  const excluded = rows.filter((t) => t.status === 'excluded').length
  const skipped = rows.filter((t) => t.status === 'skipped').length
  const { report: r, setupUs, finalizeUs } = data
  if (
    !binding ||
    data.binding !== binding ||
    ![setupUs, finalizeUs].every((v) => Number.isSafeInteger(v) && v >= 0) ||
    !tool.includes('Elixir ' + r.elixir + ' ') ||
    !tool.includes('Erlang/OTP ' + r.otp + ' ') ||
    r.ambiguous !== 0 ||
    r.result.excluded !== excluded ||
    r.result.skipped !== skipped ||
    r.unexecuted.length !== excluded + skipped ||
    r.tests.some((t) => t.status !== 'passed') ||
    !['detect/3', 'evidence/3', 'candidate/4', 'evidence_record/2'].every((f) =>
      r.installed.includes(monitorModule + '.' + f),
    )
  )
    throw new Error('monitor-binding-or-coverage')
  const only = new Set([monitorModule])
  const selected = allDomains ? new Set(Object.values(domainModules).flat()) : only
  for (const module of selected) {
    if (
      !r.installed.some(
        (mfa) => mfa.startsWith(module + '.') && !/\.(?:__info__|module_info)\//.test(mfa),
      )
    )
      throw new Error('domain-missing-installation:' + module)
  }
  if (withResolvers) relations(r, rows, api, true, allDomains)
  const targets = withResolvers ? new Set(r.targets) : selected
  const hitsFor = (modules) => {
    const calls = confirmedCalls(r, rows, api, targets, new Set(modules))
    return rows.flatMap((row) => {
      const id = key(row)
      const methods = calls.get(id)
      return methods.length ? [{ id, file: row.file, methods }] : []
    })
  }
  const hits = hitsFor(domainModules.monitor)
  inventory(rows, [...new Set(rows.map((t) => t.file))])
  const domains = {}
  if (allDomains) {
    for (const [domain, modules] of Object.entries(domainModules)) {
      const set = new Set(modules)
      domains[domain] = {
        hits: hitsFor(modules),
        installed: r.installed.filter((mfa) => matchesMethod(modules, mfa)).sort(),
        callCount: Object.entries(r.counters)
          .filter(([mfa]) => matchesMethod(modules, mfa))
          .reduce((sum, [, count]) => sum + count, 0),
        ambiguous: 0,
        asyncCalls: null,
        observedAsyncCalls: [...r.ambiguous_calls, ...r.unknown]
          .filter((call) => set.has(call.module) && call.kind !== 'direct')
          .reduce((sum, call) => sum + call.count, 0),
        asyncCoverage: 'unknown',
        unattributed: 0,
        excluded,
        skipped,
      }
    }
  }
  return {
    ...(allDomains ? { domains } : {}),
    feedbackOnly: true,
    requiresFull: true,
    binding,
    setupUs,
    finalizeUs,
    reportDigest: digest(r),
    total: rows.length,
    excluded,
    skipped,
    hits,
  }
}
