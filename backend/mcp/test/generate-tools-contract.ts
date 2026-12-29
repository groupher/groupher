import { readFileSync, writeFileSync } from 'node:fs'
import { isDeepStrictEqual } from 'node:util'

import { FEEDBACK_CATEGORIES, feedbackIntent } from '../src/feedback.ts'
import { TOOL_MANIFEST } from '../src/manifest.ts'
import { catalogEntry } from './catalog-entry.ts'

const contractPath = new URL('../../../packages/contracts/mcp/tools.contract.json', import.meta.url)
const tools = TOOL_MANIFEST.map(catalogEntry)
const contracts = [
  [
    contractPath,
    { tools, feedback: { categories: FEEDBACK_CATEGORIES, intents: feedbackIntent.options } },
  ],
] as const

for (const [path, data] of contracts) {
  if (process.argv.includes('--check')) {
    if (!isDeepStrictEqual(JSON.parse(readFileSync(path, 'utf8')), data)) {
      throw new Error(
        `${path.pathname} changed. Run pnpm --filter @groupher/mcp-server generate:tools.`,
      )
    }
  } else {
    writeFileSync(path, JSON.stringify(data, null, 2) + '\n')
  }
}
