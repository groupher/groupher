import { execFileSync } from 'node:child_process'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

import { repoRoot, contractPaths } from './registry.mjs'

// 公开合同和 Ticket 仍由 Phoenix 导出，检查模式只调用原生 --check。
const check = process.argv.includes('--check')
try {
  for (const task of ['graphql.export_public_contract', 'graphql.export_ticket_operation']) {
    execFileSync('mix', [task, ...(check ? ['--check'] : [])], {
      cwd: join(repoRoot, 'backend/api'),
      env: { ...process.env, MIX_ENV: 'test' },
      stdio: 'inherit',
    })
  }
  if (!check) {
    const paths = contractPaths('public-operations')
    const json = paths.outputs
      .filter((url) => url.pathname.endsWith('.json'))
      .map((url) => fileURLToPath(url))
    execFileSync('pnpm', ['exec', 'oxfmt', '-c', 'frontend/core/config/oxfmt.json', ...json], {
      cwd: repoRoot,
      stdio: 'inherit',
    })
  }
} catch (error) {
  console.error(error.message)
  process.exitCode = error.code === 'ENOENT' ? 11 : check && error.status === 10 ? 10 : 1
}
