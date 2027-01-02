import { spawnSync, execFileSync } from 'node:child_process'
import { readFileSync, writeFileSync } from 'node:fs'
import { resolve } from 'node:path'
const plan = JSON.parse(readFileSync('backend-plan.json'))
const partition = process.env.BACKEND_PARTITION
const shard = plan.matrix.find((s) => s.partition === partition)
if (!shard?.files.length) throw Error('unknown or empty shard')
const execution = execFileSync('git', ['rev-parse', 'HEAD'], { encoding: 'utf8' }).trim()
if (execution !== plan.execution) throw Error('backend plan execution mismatch')
const native = spawnSync('elixir', ['scripts/ci/backend-native-inventory.exs'], {
  encoding: 'utf8',
  env: { ...process.env, MIX_ENV: 'test' },
})
if (native.status !== 0) throw Error(`native Mix inventory failed: ${native.stderr}`)
const nativeInventory = JSON.parse(native.stdout)
if (JSON.stringify(nativeInventory.files) !== JSON.stringify(plan.files))
  throw Error('planned files differ from authoritative Mix loader inventory')
writeFileSync('backend-native-inventory.json', JSON.stringify(nativeInventory))
const started = Date.now()
const result = spawnSync(
  'elixir',
  [
    '-r',
    '../../scripts/ci/backend-native-loader.exs',
    '-r',
    '../../scripts/ci/backend-native-formatter.exs',
    '-r',
    '../../scripts/testgraph/formatter.exs',
    '-S',
    'mix',
    'test',
    ...shard.files,
    '--exclude',
    'skip_ci',
    '--max-cases',
    '8',
    '--max-failures',
    '1',
    '--formatter',
    'ExUnit.CLIFormatter',
    '--formatter',
    'TestGraph.Formatter',
    '--formatter',
    'GroupherCI.CoverageFormatter',
  ],
  {
    cwd: 'backend/api',
    stdio: 'inherit',
    env: {
      ...process.env,
      MIX_ENV: 'test',
      TEST_DB_NAME: `groupher_ci_${partition.replaceAll('-', '_')}`,
      TESTGRAPH_API: resolve('backend/api'),
      TESTGRAPH_EVENTS: resolve('backend-events.jsonl'),
      BACKEND_BUSINESS_EVENTS: resolve('backend-business.jsonl'),
      BACKEND_REQUESTED_FILES: JSON.stringify(shard.files),
      BACKEND_LOADED_EVENTS: resolve('backend-loaded.jsonl'),
      BACKEND_DECLARED_EVENTS: resolve('backend-declared.jsonl'),
    },
  },
)
writeFileSync(
  'backend-execution.json',
  JSON.stringify({
    planId: plan.id,
    execution,
    partition,
    files: shard.files,
    run: process.env.GITHUB_RUN_ID || 'local',
    attempt: Number(process.env.GITHUB_RUN_ATTEMPT || 1),
    started,
    finished: Date.now(),
    exit: result.status,
    signal: result.signal,
  }),
)
process.exit(result.status ?? 1)
