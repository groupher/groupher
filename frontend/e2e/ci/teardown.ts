import { execFileSync } from 'node:child_process'

import { repoRoot } from '../fixtures/seed'

// Fixtures已完成清理，Playwright关闭webServer之前证明真实Home计数仍启用。
export default function teardown() {
  if (process.env.CI === 'true') {
    execFileSync('pnpm', ['seed', 'home', 'observe', '--json'], {
      cwd: repoRoot,
      stdio: 'inherit',
    })
  }
}
