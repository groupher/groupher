import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { collect } from '../testgraph/daily.mjs'

// 仅汇总成功分片。文件耗时是用例累计值，并发执行时不能代替 suite 墙钟。
const {
  TESTGRAPH_EVENTS,
  TESTGRAPH_API,
  GITHUB_SHA,
  GITHUB_RUN_ID,
  GITHUB_RUN_ATTEMPT,
  MIX_TEST_PARTITION,
  RUNNER_TEMP,
} = process.env
const suite = {}
const rows = collect(TESTGRAPH_EVENTS, 0, false, TESTGRAPH_API, suite)
const files = new Map()
for (const row of rows) {
  if (!Number.isFinite(row.durationUs) || row.durationUs < 0) throw new Error('invalid-duration')
  const summary = files.get(row.file) ?? {
    file: row.file,
    passed: 0,
    skipped: 0,
    excluded: 0,
    durationUs: 0,
  }
  summary[row.status]++
  if (row.status === 'passed') summary.durationUs += row.durationUs
  files.set(row.file, summary)
}
const report = {
  commit: GITHUB_SHA,
  run: GITHUB_RUN_ID,
  attempt: GITHUB_RUN_ATTEMPT,
  partition: Number(MIX_TEST_PARTITION),
  ...suite,
  files: [...files.values()].sort((a, b) => b.durationUs - a.durationUs),
}
writeFileSync(join(RUNNER_TEMP, 'backend-timing.json'), JSON.stringify(report), { flag: 'wx' })
