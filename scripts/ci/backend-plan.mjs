import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, readFileSync, writeFileSync, appendFileSync } from 'node:fs'

import { backendInventory } from './backend-inventory.mjs'
import { independentBackendTest, backendTestEvidence } from './pr-plan.mjs'

// 与 Mix 原生加载过滤一致，保留默认排除的互斥实验快照。
const inventory = backendInventory()
const fullFiles = inventory.files
let files = fullFiles
let selection = 'unproven-testgraph-coverage'
if (process.env.CI_PLAN_JSON) {
  const ci = JSON.parse(process.env.CI_PLAN_JSON)
  const execution = execFileSync('git', ['rev-parse', 'HEAD'], { encoding: 'utf8' }).trim()
  if (ci.execution !== execution) throw Error('CI backend selection execution mismatch')
  const requested = ci.backendFiles
  if (ci.mode === 'selected' && Array.isArray(requested) && requested.length && !requested.includes('full-suite')) {
    if (new Set(requested).size !== requested.length || requested.some((file) => !fullFiles.includes(file)))
      throw Error('invalid selected backend file inventory')
    for (const file of requested) {
      const source = readFileSync(`backend/api/${file}`, 'utf8')
      const evidence = ci.testEvidence?.[`backend/api/${file}`]
      if (evidence?.independent !== true || !independentBackendTest(source) || evidence.after !== backendTestEvidence(null, source).after)
        throw Error('selected backend test source evidence mismatch')
    }
    files = [...requested].sort()
    selection = 'trusted-independent-test-changes'
  }
}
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
// 准备/传输暂估35s；历史逐例累计耗时不假设ExUnit八路都可并行，以150s执行预算评估片数。
// 历史只用于成本分配，未知成本保留文件，不把缺少历史当作免检证据。
const executionBudgetUs = 150 * 1e6
const desiredCount = Math.min(files.length, Math.max(1, Math.ceil(total / executionBudgetUs)))
const maxCount = selection === 'trusted-independent-test-changes' ? 2 : 6
const shardCount = Math.min(maxCount, desiredCount)
const jsCount = groups.javascript.length
  ? Math.min(groups.javascript.length, Math.max(1, Math.round(shardCount * jsWeight / total))) : 0
const allocation = {
  javascript: groups.db.length ? Math.min(jsCount, Math.max(1, shardCount - 1)) : Math.min(shardCount, groups.javascript.length),
  db: groups.db.length ? Math.min(groups.db.length, Math.max(1, shardCount - jsCount)) : 0,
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
  mode: files.length === fullFiles.length ? 'full' : 'selected',
  nativeInventory: {
    files: fullFiles,
    rawFiles: inventory.rawFiles,
    excluded: inventory.excluded,
    helpers: inventory.helpers,
  },
  reason: selection,
  scheduling: { executionBudgetUs, preparationEstimateUs: 35e6, desiredCount, maxCount },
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
