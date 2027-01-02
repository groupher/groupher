import { createHash } from 'node:crypto'
import { readdirSync, readFileSync, writeFileSync, existsSync } from 'node:fs'
import { join } from 'node:path'

import { backendInventory } from './backend-inventory.mjs'
const plan = JSON.parse(readFileSync('backend-plan.json'))
const { id, ...payload } = plan
if (createHash('sha256').update(JSON.stringify(payload)).digest('hex') !== id)
  throw Error('native plan digest mismatch')
const native = backendInventory().files
if (JSON.stringify(native) !== JSON.stringify(plan.nativeInventory.files))
  throw Error('plan does not cover native test inventory')
const seen = new Set(),
  identities = new Set(),
  costs = {},
  shards = [],
  phases = [],
  statuses = { passed: 0, skipped: 0, excluded: 0 }
const latest = new Map()
for (const dir of readdirSync('backend-artifacts')) {
  if (!dir.startsWith('backend-shard-')) continue
  const root = join('backend-artifacts', dir)
  const receipt = JSON.parse(readFileSync(join(root, 'backend-execution.json')))
  if (
    receipt.run !== (process.env.GITHUB_RUN_ID || 'local') ||
    !Number.isInteger(receipt.attempt) ||
    receipt.attempt < 1 ||
    receipt.attempt > Number(process.env.GITHUB_RUN_ATTEMPT || 1)
  )
    throw Error('invalid native attempt identity')
  if (receipt.planId !== plan.id) {
    if (receipt.attempt >= Number(process.env.GITHUB_RUN_ATTEMPT || 1))
      throw Error('current attempt uses a different native plan')
    continue
  }
  const previous = latest.get(receipt.partition)
  if (previous?.receipt.attempt === receipt.attempt) throw Error('duplicate native shard receipt')
  if (!previous || receipt.attempt > previous.receipt.attempt)
    latest.set(receipt.partition, { root, receipt })
}
for (const { root, receipt } of latest.values()) {
  const actualInventory = JSON.parse(readFileSync(join(root, 'backend-native-inventory.json')))
  if (
    JSON.stringify(actualInventory.files) !== JSON.stringify(plan.nativeInventory.files) ||
    JSON.stringify(actualInventory.helpers) !== JSON.stringify(plan.nativeInventory.helpers)
  )
    throw Error('authoritative Mix inventory differs from plan')
  const shard = plan.matrix.find((s) => s.partition === receipt.partition)
  if (
    !shard ||
    receipt.planId !== plan.id ||
    receipt.execution !== plan.execution ||
    receipt.exit !== 0 ||
    receipt.signal ||
    shards.includes(receipt.partition)
  )
    throw Error('invalid native receipt')
  if (JSON.stringify(receipt.files) !== JSON.stringify(shard.files))
    throw Error('native manifest mismatch')
  const events = readFileSync(join(root, 'backend-events.jsonl'), 'utf8')
    .trim()
    .split('\n')
    .map(JSON.parse)
  if (!Number.isFinite(events.at(-1)?.suite?.run)) throw Error('incomplete ExUnit suite')
  phases.push({
    partition: receipt.partition,
    phases: readFileSync(join(root, 'backend-phases.jsonl'), 'utf8')
      .trim()
      .split('\n')
      .map(JSON.parse),
    native: { start: receipt.started, finish: receipt.finished },
    business: existsSync(join(root, 'backend-business.jsonl'))
      ? readFileSync(join(root, 'backend-business.jsonl'), 'utf8')
          .trim()
          .split('\n')
          .map(JSON.parse)
      : [],
  })
  const loaded = new Set(
    readFileSync(join(root, 'backend-loaded.jsonl'), 'utf8')
      .trim()
      .split('\n')
      .map((line) => JSON.parse(line).file),
  )
  if (loaded.size !== shard.files.length || shard.files.some((file) => !loaded.has(file)))
    throw Error('native loader omitted or added requested files')
  const declaredRows = readFileSync(join(root, 'backend-declared.jsonl'), 'utf8')
    .trim()
    .split('\n')
    .map(JSON.parse)
  if (declaredRows.at(-1)?.suite !== true) throw Error('incomplete independent ExUnit declarations')
  const declarationKey = (row) => JSON.stringify([row.file, row.module, row.name])
  const declared = new Set(declaredRows.slice(0, -1).map(declarationKey))
  if (declared.size !== declaredRows.length - 1) throw Error('duplicate independent declaration')
  const observed = new Set()
  for (const event of events.slice(0, -1)) {
    if (
      !['passed', 'skipped', 'excluded'].includes(event.status) ||
      typeof event.file !== 'string' ||
      !event.file ||
      typeof event.module !== 'string' ||
      !event.module ||
      typeof event.name !== 'string' ||
      !event.name
    )
      throw Error('unexpected test identity or failure')
    const identity = JSON.stringify([event.file, event.module, event.name])
    if (identities.has(identity) || !Number.isFinite(event.durationUs) || event.durationUs < 0)
      throw Error('duplicate case identity or invalid timing')
    identities.add(identity)
    statuses[event.status]++
    observed.add(identity)
    const row = (costs[event.file] ||= { durationUs: 0 })
    if (event.status === 'passed') row.durationUs += event.durationUs
  }
  if (observed.size !== declared.size || [...declared].some((identity) => !observed.has(identity)))
    throw Error('native case declarations do not match actual formatter events')
  for (const file of shard.files) {
    if (seen.has(file) || !loaded.has(file))
      throw Error(`missing or duplicate native file: ${file}`)
    seen.add(file)
  }
  shards.push(receipt.partition)
}
if (!statuses.passed || seen.size !== plan.files.length || shards.length !== plan.matrix.length)
  throw Error('incomplete native coverage')
writeFileSync(
  '.backend-costs.json',
  JSON.stringify({ schema: 1, execution: plan.execution, files: costs }),
)
writeFileSync(
  'ci-backend-receipt.json',
  JSON.stringify({
    planId: process.env.CI_PLAN_ID || '',
    execution: plan.execution,
    head: process.env.PR_HEAD || plan.execution,
    run: process.env.GITHUB_RUN_ID || 'local',
    attempt: Number(process.env.GITHUB_RUN_ATTEMPT || 1),
    domain: 'backend',
    backendPlanId: plan.id,
    ciScope: process.env.CI_SCOPE || 'all',
    capabilities: (process.env.CI_PLAN_JSON
      ? JSON.parse(process.env.CI_PLAN_JSON).targets.backendCapabilities
      : ['native', 'validate', 'integration', 'contracts', 'search']
    ).filter(
      (cap) =>
        !process.env.CI_SCOPE ||
        process.env.CI_SCOPE === 'all' ||
        ['native', 'integration', 'search'].includes(cap),
    ),
    files: [...seen].sort(),
    shards,
    phases,
    cases: identities.size,
    statuses,
  }),
)
