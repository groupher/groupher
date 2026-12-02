import { execFileSync } from 'node:child_process'

import { repoRoot } from '../fixtures/seed'

export default function prepare() {
  if (process.env.CI === 'true')
    execFileSync('pnpm', ['--silent', 'seed', 'home', 'prepare', '--json'], {
      cwd: repoRoot,
      stdio: 'inherit',
    })
}
