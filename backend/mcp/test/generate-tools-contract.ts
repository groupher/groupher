import { execFileSync } from 'node:child_process'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { isDeepStrictEqual } from 'node:util'

import { contractPaths, repoRoot } from '../../../packages/contracts/scripts/registry.mjs'
import { FEEDBACK_CATEGORIES, feedbackIntent } from '../src/feedback.ts'
import { TOOL_MANIFEST } from '../src/manifest.ts'
import { catalogEntry } from './catalog-entry.ts'

const [contractPath] = contractPaths('mcp-tools').outputs
const tools = TOOL_MANIFEST.map(catalogEntry)
const contracts = [
  [
    contractPath,
    { tools, feedback: { categories: FEEDBACK_CATEGORIES, intents: feedbackIntent.options } },
  ],
] as const

/** 格式化内存中的产物；仅执行器不存在时返回环境错误，其他子进程错误保持普通失败。 */
function formatContract(path: URL, data: unknown) {
  try {
    return execFileSync(
      'pnpm',
      [
        'exec',
        'oxfmt',
        '-c',
        `${repoRoot}/frontend/core/config/oxfmt.json`,
        `--stdin-filepath=${fileURLToPath(path)}`,
      ],
      { cwd: repoRoot, input: JSON.stringify(data, null, 2) + '\n', encoding: 'utf8' },
    )
  } catch (error) {
    if (!(error instanceof Error) || !('code' in error) || error.code !== 'ENOENT') throw error
    console.error(error.message)
    process.exit(11)
  }
}

const stale = []
for (const [path, data] of contracts) {
  if (process.argv.includes('--check')) {
    if (!isDeepStrictEqual(JSON.parse(readFileSync(path, 'utf8')), data)) {
      stale.push(path.pathname)
    }
  } else {
    const formatted = formatContract(path, data)
    mkdirSync(new URL('.', path), { recursive: true })
    writeFileSync(path, formatted)
  }
}

if (stale.length) {
  console.error(`${stale.join('\n')} changed. Run pnpm contracts:generate --only mcp-tools.`)
  process.exitCode = 10
}
