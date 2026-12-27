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
    execFileSync('pnpm', ['--silent', 'seed', 'home', 'prepare', '--json'], {
      cwd: repoRoot,
      stdio: 'inherit',
    })
  }
}
