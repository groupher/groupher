import { spawnSync } from 'node:child_process'
import { appendFileSync } from 'node:fs'
import { resolve } from 'node:path'
const [phase, command, ...args] = process.argv.slice(2)
if (!phase || !command) throw Error('expected phase and command')
const start = Date.now()
const result = spawnSync(command, args, { stdio: 'inherit', env: process.env })
appendFileSync(
  process.env.BACKEND_PHASES ||
    resolve(process.env.GITHUB_WORKSPACE || '.', 'backend-phases.jsonl'),
  JSON.stringify({ phase, start, finish: Date.now(), exit: result.status, signal: result.signal }) +
    '\n',
)
process.exit(result.status ?? 1)
