import { readFile, writeFile } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'

import { contractPaths } from './registry.mjs'

const paths = contractPaths('view-counting')
const source = JSON.parse(await readFile(paths.inputs[0], 'utf8'))
const tsTarget = paths.outputs[0]

const ts = `// Generated from view-counting.json by scripts/generate-view-counting-contract.mjs. Do not edit directly.
export const VIEW_COUNTING_CONTRACT = {
  version: ${source.version},
  humanMinVisibleMs: ${source.humanMinVisibleMs},
} as const
`

const outputs = [[tsTarget, ts]]

if (process.argv.includes('--check')) {
  const mismatches = []
  for (const [target, expected] of outputs) {
    const actual = await readFile(target, 'utf8')
    if (actual !== expected) mismatches.push(fileURLToPath(target))
  }
  if (mismatches.length) {
    console.error(`Generated view-counting contract is stale:\n${mismatches.join('\n')}`)
    process.exitCode = 10
  }
} else {
  await Promise.all(outputs.map(([target, content]) => writeFile(target, content)))
}
