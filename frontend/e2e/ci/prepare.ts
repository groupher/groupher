import { execFileSync } from 'node:child_process'

import { repoRoot } from '../fixtures/seed'

export default function prepare() {
  if (process.env.CI === 'true') {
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
          stdio: 'inherit',
        })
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
      scenario('summary', [
        '--system',
        '--plan',
        `${output}/plan.json`,
        '--artifacts',
        output,
        '--output',
        `${output}/summary.json`,
      ])
    }
    execFileSync('pnpm', ['--silent', 'seed', 'home', 'prepare', '--json'], {
      cwd: repoRoot,
      stdio: 'inherit',
    })
  }
}
