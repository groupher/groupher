import { execFileSync } from 'node:child_process'
import { existsSync, readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { join } from 'node:path'

import { repoRoot } from '../fixtures/seed'
import { runtimeForShard } from './runtime-plan.mjs'

export default function prepare() {
  if (process.env.CI === 'true') {
    execFileSync('pnpm', ['seed', 'home', 'observe', '--json'], { cwd: repoRoot, stdio: 'inherit' })
    if (process.env.SCENARIO_BS2 === '1') {
      const probe = (action: string) =>
        execFileSync('bun', ['scripts/scenarios/bs2-ci.mjs', action], {
          cwd: repoRoot,
          stdio: 'inherit',
        })
      probe('identity')
      try {
        probe('interrupt')
      } finally {
        probe('recover')
      }
    }
    if (process.env.SCENARIO_BS3 === '1') {
      const output = '.playwright/scenarios/bs3-ci'
      const scenario = (script: string, args: string[]) =>
        execFileSync('bun', [`scripts/scenarios/${script}.mjs`, ...args], {
          cwd: repoRoot,
          // BS3 的系统计划必须从完整浏览器注册表生成。
          env: { ...process.env, SCENARIO_E2E_SHARD: '' },
          stdio: 'inherit',
        })
      const key = 'post.upvote.roundtrip'
      const plan = `${output}/plan.json`
      try {
        scenario('run', [
          'post.upvote',
          'post.undo-upvote',
          '--check',
          'system',
          '--head',
          process.env.SCENARIO_HEAD!,
          '--output',
          output,
        ])
      } catch (error) {
        const reportPath = join(repoRoot, output, 'system', key, 'report.json')
        if (existsSync(reportPath)) {
          const report = JSON.parse(readFileSync(reportPath, 'utf8'))
          if (report.cleanup === 'pending' && report.seedRun) {
            scenario('recover', ['--plan', plan, '--key', key, '--run', report.seedRun])
            writeFileSync(
              join(repoRoot, output, 'recovery.json'),
              JSON.stringify({ key, plan: report.plan, run: report.seedRun, cleanup: 'cleaned' }),
            )
          }
        }
        throw error
      }
      scenario('summary', [
        '--system',
        '--plan',
        plan,
        '--artifacts',
        output,
        '--output',
        `${output}/summary.json`,
      ])
    }
    const runtime = runtimeForShard()
    if (!runtime.data.includes('home')) throw new Error('Missing home data prerequisite')
    const preparedHome = JSON.parse(
      readFileSync(join(repoRoot, 'backend/api/_build/dev/.ci-db/restored-browser.json'), 'utf8'),
    )
    if (
      preparedHome.execution !== process.env.SCENARIO_HEAD ||
      preparedHome.run !== process.env.GITHUB_RUN_ID ||
      preparedHome.database !== process.env.DB_NAME ||
      preparedHome.profile !== 'browser' ||
      preparedHome.home?.posts !== 4 ||
      preparedHome.home?.changelogs !== 3
    )
      throw new Error('Missing same-run isolated Home fixture; refusing duplicate initialization')
    const serviceStarts = readFileSync(
      join(repoRoot, '.playwright/scenarios/service-processes.jsonl'),
      'utf8',
    )
      .trim()
      .split('\n')
      .map((line) => JSON.parse(line))
      .filter((entry) => entry.event === 'service.start')
    if (
      serviceStarts.length !== runtime.services.length ||
      new Set(serviceStarts.map((entry) => entry.service)).size !== runtime.services.length ||
      serviceStarts.some(
        (entry) =>
          !runtime.services.includes(entry.service) ||
          entry.run !== process.env.GITHUB_RUN_ID ||
          entry.head !== process.env.SCENARIO_HEAD ||
          !Number.isInteger(entry.pid),
      )
    )
      throw new Error('Actual isolated service starts differ from the runtime plan')
    const shardPlan = JSON.parse(
      readFileSync(
        join(
          repoRoot,
          process.env.SCENARIO_SHARD_PLAN || '.playwright/scenarios/browser-shard-plan.json',
        ),
        'utf8',
      ),
    )
    mkdirSync(join(repoRoot, '.playwright/scenarios'), { recursive: true })
    writeFileSync(
      join(repoRoot, '.playwright/scenarios/browser-runtime.json'),
      JSON.stringify({
        version: 1,
        run: process.env.GITHUB_RUN_ID,
        attempt: process.env.GITHUB_RUN_ATTEMPT,
        head: process.env.SCENARIO_HEAD,
        shard: process.env.SCENARIO_E2E_SHARD || 'single',
        runtime,
        runtimeDigest: shardPlan.runtimeDigest,
        serviceStarts,
        homePrepared: true,
        homeSource: 'isolated-template',
        database: preparedHome.database,
        restoreId: preparedHome.restoreId,
        homeObservation: 'pending-full-interval-verification',
      }),
    )
  }
}
