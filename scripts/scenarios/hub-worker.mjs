import { readFileSync, renameSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

import { serveScenarioSupervisor } from './hub-supervisor.mjs'
import { runPlan } from './run.mjs'
import { summarizeSystem } from './summary.mjs'

async function execute({ plan, keys, instance }, signal, progress) {
  const output = await runPlan(plan, {
    side: 'candidate',
    check: ['system'],
    control: { instance, signal, progress },
  })
  const reports = keys.map((key) =>
    JSON.parse(readFileSync(join(output, 'system', key, 'report.json'), 'utf8')),
  )
  const summary = summarizeSystem(plan, reports, {
    workflow: 'local',
    run: 'local',
    attempt: '1',
    job: 'system',
  })
  const file = join(output, 'summary.json')
  writeFileSync(file + '.tmp', JSON.stringify(summary, null, 2))
  renameSync(file + '.tmp', file)
  const cleanup = reports.some((report) => report.cleanup === 'pending')
    ? 'pending'
    : reports.every((report) => report.cleanup === 'cleaned' || report.blocked)
      ? 'cleaned'
      : 'unconfirmed'
  return { passed: summary.passed, cleanup }
}

serveScenarioSupervisor(execute)
