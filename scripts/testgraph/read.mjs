import { realpathSync } from 'node:fs'
import { pathToFileURL } from 'node:url'
import { assertionValues } from '../verification/instances.mjs'
import { readVerifications } from '../verification/reader.mjs'

/** 按视图筛选已有 TestGraph 验证详情，缺少图证据时返回无数据。 */
export function fields(detail, view = 'summary') {
  if (!detail?.plan.policy.graph) return { error: 'no_data' }
  if (view === 'full') return detail
  const {
    snapshot: s,
    row,
    plan: {
      policy: { graph },
    },
  } = detail
  const { mode, cache, unknown, files } = graph
  const base = { row, planDigest: s.bind.planDigest, feedbackOnly: true }
  switch (view) {
    case 'summary':
      return {
        ...base,
        counts: s.counts,
        progress: s.activity.progress,
        firstFailure: s.activity.firstFailure,
        mode,
        cache,
        unknown,
      }
    case 'impact':
      return { ...base, mode, cache, unknown, priority: files.filter((f) => f.reasons.length) }
    case 'diagnostics':
      return {
        ...base,
        firstFailure: s.activity.firstFailure,
        failures: s.failures.map((issue) => ({
          ...issue,
          assertion: assertionValues(issue.errorRef),
        })),
      }
    default:
      throw new Error('需要 summary、impact、diagnostics 或 full')
  }
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [id, attempt, view] = process.argv.slice(2)
  if (id === 'active' && !attempt) {
    const { runs, unavailable } = await readVerifications(realpathSync('.'))
    console.log(
      JSON.stringify({
        runs: runs.filter(
          (row) => row.source === 'local' && ['running', 'planned'].includes(row.state),
        ),
        unavailable,
      }),
    )
  } else {
    if (!id || !attempt) throw new Error('需要 verificationId 和 attempt')
    const result = fields(
      await readVerifications(realpathSync('.'), { id, attempt: Number(attempt) }),
      view,
    )
    if (result.error) process.exitCode = 1
    console.log(JSON.stringify(result))
  }
}
