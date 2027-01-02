import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, readFileSync, writeFileSync, appendFileSync } from 'node:fs'

import { backendInventory } from './backend-inventory.mjs'

// 与 Mix 原生加载过滤一致，保留默认排除的互斥实验快照。
const inventory = backendInventory()
const { files } = inventory
const seedFile = new URL('./backend-history.json', import.meta.url)
const costFile =
  process.env.BACKEND_COST_FILE ||
  (existsSync('.backend-costs.json') ? '.backend-costs.json' : seedFile)
let history = {}
if (existsSync(costFile)) history = JSON.parse(readFileSync(costFile)).files || {}
const runtimePattern = /System\.cmd|:os\.cmd|Port\.open|node_modules|\b(?:pnpm|bun|tsx)\b/
const sharedFiles = execFileSync(
  'git',
  [
    'ls-files',
    '--cached',
    '--others',
    '--exclude-standard',
    '-z',
    'backend/api/lib',
    'backend/api/test',
    'backend/api/dev/seed',
  ],
  { encoding: 'utf8' },
)
  .split('\0')
  .filter((p) => /\.exs?$/.test(p) && !p.endsWith('_test.exs'))
// 明确的 git 子进程由 runner 自带工具满足；其他未知子进程保守保留 JS 能力。
const runtimeSource = (source) => source.replace(/System\.cmd\(\s*"git"\s*,/g, 'System.git(')
const sharedJavascript = sharedFiles.some((file) =>
  runtimePattern.test(runtimeSource(readFileSync(file, 'utf8'))),
)
const cross = (file) =>
  sharedJavascript ||
  /production_seed\/|^dev\/seed\//.test(file) ||
  /System\.cmd|:os\.cmd|Port\.open|Code\.(?:require_file|eval_file)|node_modules|\b(?:pnpm|bun|tsx)\b/.test(
    runtimeSource(readFileSync(`backend/api/${file}`, 'utf8')),
  )
const cost = (file) =>
  Number.isFinite(history[file]?.durationUs) && history[file].durationUs > 0
    ? history[file].durationUs
    : Math.max(1000, readFileSync(`backend/api/${file}`, 'utf8').split('\n').length * 1000)
const groups = { db: files.filter((f) => !cross(f)), javascript: files.filter(cross) }
const total = Object.values(groups)
  .flat()
  .reduce((sum, file) => sum + cost(file), 0)
const jsWeight = groups.javascript.reduce((sum, file) => sum + cost(file), 0)
const jsCount = groups.javascript.length
  ? Math.min(groups.javascript.length, Math.max(1, Math.min(4, Math.round((8 * jsWeight) / total))))
  : 0
const allocation = {
  javascript: groups.db.length ? jsCount : Math.min(8, groups.javascript.length),
  db: Math.min(groups.db.length, 8 - jsCount),
}
// 历史尾部观察只作为分布约束，不虚构逐文件实测耗时。
const tailFiles = new Set([
  'test/groupher_server/cms/assets_test.exs',
  'test/groupher_server/cms/interactions/async_publication_test.exs',
  'test/groupher_server/cms/tickets/mixed_interaction_test.exs',
  'test/groupher_server/cms/press_test.exs',
])
const matrix = []
for (const [capability, members] of Object.entries(groups)) {
  if (!members.length) continue
  const count = allocation[capability]
  const bins = Array.from({ length: count }, (_, i) => ({
    partition: `${capability}-${i + 1}`,
    javascript: capability === 'javascript',
    files: [],
    estimatedUs: 0,
  }))
  for (const file of [...members].sort((a, b) => cost(b) - cost(a) || a.localeCompare(b))) {
    const separated = tailFiles.has(file)
      ? bins.filter((bin) => !bin.files.some((member) => tailFiles.has(member)))
      : bins
    const bin = [...(separated.length ? separated : bins)].sort(
      (a, b) => a.estimatedUs - b.estimatedUs || a.partition.localeCompare(b.partition),
    )[0]
    bin.files.push(file)
    bin.estimatedUs += cost(file)
  }
  matrix.push(...bins)
}
const sha = execFileSync('git', ['rev-parse', 'HEAD'], { encoding: 'utf8' }).trim()
const plan = {
  schema: 1,
  execution: sha,
  mode: 'full',
  nativeInventory: {
    rawFiles: inventory.rawFiles,
    excluded: inventory.excluded,
    helpers: inventory.helpers,
  },
  reason: 'unproven-testgraph-coverage',
  files,
  matrix,
  sharedJavascript,
  costSource: existsSync(costFile)
    ? costFile === seedFile
      ? 'R25-R27-median-with-size-fallback'
      : 'historical-cache-with-size-fallback'
    : 'source-size-fallback',
}
plan.id = createHash('sha256').update(JSON.stringify(plan)).digest('hex')
writeFileSync(process.env.BACKEND_PLAN_FILE || 'backend-plan.json', JSON.stringify(plan))
if (process.env.GITHUB_OUTPUT)
  appendFileSync(
    process.env.GITHUB_OUTPUT,
    `matrix=${JSON.stringify({ include: matrix })}\nattempt=${process.env.GITHUB_RUN_ATTEMPT || 1}\n`,
  )
