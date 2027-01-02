import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { parseArgs } from 'node:util'

import { keyFor, refFields, registryInventory } from './registry.mjs'
import { discover, readRegistry, root } from './validate.mjs'

const compare = (a, b) => a.localeCompare(b, 'en')
const globalPaths = [
  'scripts',
  'scenarios/schema',
  'scenarios/support',
  'scenarios/system',
  'scenarios/sql-samples.json',
  'scenarios/browser-steps.json',
  'scenarios/.bun-version',
  'packages',
  'contracts',
  'local/dev-hub',
  'ops/postgres',
  'frontend/mock-server',
  'frontend/e2e/playwright.config.ts',
  'backend/api/sdk/gql',
  'package.json',
  'pnpm-lock.yaml',
  'pnpm-workspace.yaml',
  'codegen.ts',
  '.github/workflows/e2e-scenarios.yml',
  '.github/workflows/scenario-performance.yml',
  '.github/workflows/build-community.yml',
  '.github/workflows/scenario-nightly.yml',
]
// 这些工具只规划/汇总前端测试，不参与 SQL 文档、夹具或采样执行。
// 仅豁免核对过的文件；新增或未知脚本继续作为公共输入。
const sqlUnrelatedTools = new Set([
  'scripts/ci/frontend-impact.mjs',
  'scripts/ci/frontend-impact.test.mjs',
  'scripts/ci/frontend-vitest-matrix.mjs',
  'scripts/ci/frontend-vitest-report.mjs',
  'scripts/ci/frontend-vitest-report.test.mjs',
  'scripts/ci/frontend-vitest-history.json',
  'scripts/ci/vitest-module-timing.mjs',
])
const domains = {
  'accounts.json': [
    'frontend/core/ui/AccountUnit',
    'frontend/e2e/fixtures/private-member',
    'backend/api/lib/groupher_server/cms/tickets',
    'backend/api/lib/groupher_server_web/resolvers/cms/tickets',
    'frontend/core/query/inbox',
    'frontend/core/query/inboxOperation',
    'frontend/core/stores/account',
    'backend/api/lib/groupher_server/accounts',
    'backend/api/lib/groupher_server/messaging',
    'backend/api/lib/groupher_server_web/resolvers/accounts',
    'backend/api/lib/groupher_server_web/schema/account',
  ],
  'search.json': [
    'frontend/core/ui/SearchBox',
    'frontend/core/query/search',
    'frontend/core/schemas/pages/search',
    'frontend/core/unit/PostThread/ArticlesFilter',
    'backend/api/lib/groupher_server/search',
    'backend/api/lib/groupher_server/cms/search_artiments',
    'backend/api/lib/groupher_server_web/resolvers/cms/search',
    'backend/api/lib/groupher_server_web/schema/cms/cms_queries',
    'backend/api/lib/groupher_server_web/schema/cms/cms_metrics',
  ],
  'landing.json': ['frontend/landing'],
  'assets.json': [
    'frontend/workspace/src/routes/$community/assets.tsx',
    'frontend/core/unit/DsbThread/AssetsHub',
    'frontend/core/unit/DsbThread/schema/assets',
    'backend/api/lib/groupher_server/cms/assets',
  ],
  'background.json': [
    'backend/api/lib/groupher_server/cms/outbox',
    'backend/api/lib/groupher_server/jobs',
  ],
  'blog.json': ['frontend/community/src/routes/$community/blog'],
  'changelog.json': [
    'frontend/community/src/routes/$community/changelog',
    'frontend/core/unit/ChangelogThread',
  ],
  'doc.json': ['frontend/community/src/routes/$community/doc', 'frontend/core/unit/DocThread'],
  'comment.json': [
    'frontend/core/unit/Comments',
    'frontend/core/query/comment',
    'backend/api/lib/groupher_server/cms/comments',
  ],
  'post.json': [
    'frontend/community/src/routes/$community/post',
    'frontend/core/unit/PostThread',
    'frontend/core/unit/ArticleView',
    'frontend/core/query/mutation/article',
  ],
  'dashboard.json': ['frontend/workspace', 'frontend/core/unit/DsbThread'],
  'monitor.json': [
    'frontend/workspace/src/routes/$community/monitoring',
    'frontend/workspace/src/features/monitor',
    'backend/api/lib/groupher_server/monitor',
    'backend/mcp',
  ],
  'community.json': ['frontend/community'],
  'ticket.json': [
    'frontend/community/src/routes/$community/ticket',
    'frontend/community/src/routes/$community/kanban',
    'frontend/workspace/src/routes/$community/kanban',
    'frontend/core/unit/DsbThread/Kanban',
    'frontend/core/unit/KanbanThread',
  ],
}

/** 生成计划和产物共用的 SHA256 摘要。 */
export const digest = (data) =>
  createHash('sha256')
    .update(typeof data === 'string' || Buffer.isBuffer(data) ? data : JSON.stringify(data))
    .digest('hex')
const git = (...args) => execFileSync('git', args, { cwd: root, encoding: 'utf8' }).trimEnd()
const beneath = (file, prefix) => file === prefix || file.startsWith(prefix + '/')
const under = (file, paths) => paths.some((prefix) => beneath(file, prefix))

/** 合并基线与候选预算，保留已批准的触发范围和候选新增路径。 */
export function readBudgets(baseline, candidateRoot = root) {
  const paths = ['scenarios/budgets/sql.json', 'scenarios/budgets/bundle.json']
  const approved = git('ls-tree', '--name-only', baseline, '--', ...paths)
    .split('\n')
    .filter(Boolean)
    .flatMap((path) => JSON.parse(git('show', `${baseline}:${path}`)).budgets)
  const proposed = paths.flatMap((path) => {
    try {
      const { budgets } = JSON.parse(readFileSync(join(candidateRoot, path), 'utf8'))
      if (!Array.isArray(budgets)) throw new Error(`预算分区无效 ${path}`)
      return budgets
    } catch (error) {
      if (error.code === 'ENOENT') return []
      throw error
    }
  })
  return [...approved, ...proposed]
}

function defaults(entry, file, check) {
  const known = domains[entry.registry]
  if (!known && !entry.requirements?.length)
    throw new Error(`无默认触发范围 ${entry.registry}，请维护领域映射`)
  const domain = known?.some(
    (path) => beneath(file, path) || file.startsWith(path + '.') || file.startsWith(path + 'Page.'),
  )
  if (domain && !(check === 'sql' && entry.registry === 'community.json')) return '领域默认范围'
  // SQL 请求文档从 GraphQL 源生成；UI 公共依赖不等于 SQL 公共依赖。
  if (check === 'sql' && file.startsWith('frontend/')) {
    return under(file, ['frontend/core/query', 'frontend/core/schemas', 'frontend/core/lib/graphql'])
      ? 'GraphQL 选集共享依赖'
      : null
  }
  if (
    under(file, [
      'frontend/core',
      'frontend/icons',
      'backend/api/lib',
      'backend/api/config',
      'backend/api/schema.graphql',
      'backend/api/priv',
      'backend/api/mix.lock',
      'backend/api/mix.exs',
      'backend/auth',
      'frontend/community/app.config.ts',
      'frontend/community/package.json',
    ])
  ) {
    return '共享依赖'
  }
  if (file.startsWith('frontend/community/') && entry.registry !== 'dashboard.json') {
    return 'Community 共用入口'
  }
  return null
}

/** 按文件或显式业务 ID 生成执行键去重后的计划。 */
export function makePlan({
  entries,
  units,
  budgets = [],
  files = [],
  ids = [],
  checks = [],
  full = false,
  scheduled = false,
  identity = {},
}) {
  for (const check of checks) if (!(check in refFields)) throw new Error(`未知执行器 ${check}`)
  for (const id of ids)
    if (!entries.some((entry) => entry.id === id)) throw new Error(`未知业务场景 ${id}`)

  const selected = {}
  const scenarios = {}
  const systemGaps = []
  const budgetTriggers = new Map()
  for (const { check, key, triggers } of budgets) {
    const id = `${check}/${key}`
    const paths = budgetTriggers.get(id) ?? new Set()
    for (const path of triggers) paths.add(path)
    budgetTriggers.set(id, paths)
  }
  for (const entry of entries) {
    if (ids.length && !ids.includes(entry.id)) continue
    for (const [check, config] of Object.entries(entry.checks)) {
      if (checks.length && !checks.includes(check)) continue
      // Load runs only through its opt-in local command and scheduled workflow.
      if (check === 'load' && !checks.includes(check)) continue
      for (const ref of config[refFields[check]]) {
        const key = keyFor(check, entry.id, ref)
        const unit = units[check].get(key)
        if (!unit) throw new Error(`缺少执行键 ${check}/${key}`)
        if (unit.scheduled && !scheduled) continue
        const triggers = [...(budgetTriggers.get(`${check}/${key}`) ?? [])]
        const source =
          check === 'e2e' || check === 'ssr'
            ? 'frontend/e2e/scenarios/' + unit.source.replace(/:\d+$/, '')
            : unit.source
        const reasons =
          full || ids.includes(entry.id)
            ? ['显式运行']
            : files.flatMap((file) => {
                if (
                  file === source ||
                  file === `scenarios/registry/${entry.registry}` ||
                  under(file, ['scenarios/budgets', 'scenarios/policy.json'])
                )
                  return [file]
                if (
                  under(file, globalPaths) &&
                  !(check === 'sql' && sqlUnrelatedTools.has(file))
                )
                  return [file + '（公共输入）']
                if (under(file, triggers)) return [file + '（预算触发）']
                if (check === 'bundle') {
                  return under(file, [
                    `frontend/${unit.app}`,
                    'frontend/core',
                    'frontend/icons',
                    ...(entry.triggers ?? []),
                  ])
                    ? [file]
                    : []
                }
                if (
                  check === 'sql' &&
                  under(file, [
                    'backend/api/test/performance/support',
                    'backend/api/test/test_helper.exs',
                  ])
                )
                  return [file]
                if (
                  (check === 'e2e' || check === 'ssr') &&
                  under(file, [
                    'frontend/e2e/fixtures',
                    'frontend/e2e/ci',
                    'frontend/e2e/reporters',
                    'frontend/e2e/playwright.scenarios.config.ts',
                  ])
                )
                  return [file]
                if (under(file, entry.triggers ?? [])) return [file + '（追加触发）']
                if (
                  check === 'sql' &&
                  unit.expectedSamples?.some((sample) => typeof sample.scalePath === 'string')
                ) {
                  return under(file, [
                    'backend/api/lib',
                    'backend/api/config',
                    'backend/api/priv',
                    'backend/api/schema.graphql',
                    'backend/api/mix.exs',
                    'backend/api/mix.lock',
                  ])
                    ? [file]
                    : []
                }
                const reason = defaults(entry, file, check)
                return reason ? [file + '（' + reason + '）'] : []
              })
        if (!reasons.length) continue
        scenarios[entry.id] ??= {}
        ;(scenarios[entry.id][check] ??= []).push(key)
        selected[check] ??= {}
        const task = (selected[check][key] ??= { ...unit, owners: [], reasons: [] })
        task.owners.push(entry.id)
        task.reasons = [...new Set([...task.reasons, ...reasons])].sort(compare)
      }
    }
  }

  // 缺口只属于直接选中的目标，后续共享引用只扩展已有执行键的证据归属。
  if (!checks.length || checks.includes('system')) {
    for (const entry of entries) {
      if (!entry.requirements?.length) continue
      const selectedOwner = scenarios[entry.id]?.system
      if (!selectedOwner && ids.length && !ids.includes(entry.id)) continue
      const affected = files.some(
        (file) =>
          file === `scenarios/registry/${entry.registry}` ||
          under(file, globalPaths) ||
          under(file, entry.triggers ?? []) ||
          defaults(entry, file),
      )
      if (!selectedOwner && !full && !ids.includes(entry.id) && !affected) continue
      for (const item of entry.requirements) {
        if (!item.steps.length) systemGaps.push({ id: entry.id, name: item.name })
      }
    }
  }
  // Run a shared unit once, and credit every registry owner of the selected unit.
  for (const entry of entries) {
    for (const [check, config] of Object.entries(entry.checks)) {
      for (const ref of config[refFields[check]]) {
        const key = keyFor(check, entry.id, ref)
        const task = selected[check]?.[key]
        if (!task || task.owners.includes(entry.id)) continue
        task.owners.push(entry.id)
        scenarios[entry.id] ??= {}
        ;(scenarios[entry.id][check] ??= []).push(key)
      }
    }
  }

  const payload = {
    version: 1,
    ...identity,
    files: files.toSorted(compare),
    scenarios,
    selected,
    ...(systemGaps.length ? { systemGaps } : {}),
  }
  return { ...payload, id: digest(payload) }
}

function workspaceFiles() {
  return [
    ...new Set(
      [
        ...git('diff', '--no-renames', '--name-only', '-z', 'HEAD').split('\0'),
        ...git('ls-files', '-z', '--others', '--exclude-standard').split('\0'),
      ].filter(Boolean),
    ),
  ].sort(compare)
}

/** 固定提交模式仅接受干净的源文件。 */
export function assertCleanWorkspace() {
  const files = workspaceFiles()
  if (files.length) {
    throw new Error(
      `固定提交模式要求干净的工作区，发现变更路径：\n${files.map((file) => JSON.stringify(file)).join('\n')}`,
    )
  }
}

/** 固定本地 checkout 中已修改和未跟踪文件的内容。 */
export function workingRevision() {
  return digest(
    workspaceFiles().map((file) => {
      try {
        return [file, digest(readFileSync(join(root, file)))]
      } catch (error) {
        if (error.code !== 'ENOENT') throw error
        return [file, null]
      }
    }),
  )
}

/** 从当前 checkout、Git 差异和原生发现结果生成可复现计划。 */
export function createPlan({ base, head, files, ids, checks, full, scheduled }) {
  if (head) assertCleanWorkspace()
  const entries = readRegistry()
  const checked = registryInventory(discover(), entries)
  if (checked.errors.length) throw new Error(checked.errors.join('\n'))
  if (head && git('rev-parse', 'HEAD') !== git('rev-parse', head))
    throw new Error('候选版本与当前 checkout 不符')
  const candidate = git('rev-parse', 'HEAD')
  const anchor = base && /^0+$/.test(base) ? candidate + '^' : (base ?? candidate)
  const baseline = git('rev-parse', anchor)
  const changed = [
    ...new Set(
      files.length
        ? files
        : [
            ...git('diff', '--no-renames', '--name-only', '-z', baseline, head ?? 'HEAD').split(
              '\0',
            ),
            ...(!head ? workspaceFiles() : []),
          ].filter(Boolean),
    ),
  ]

  if (head) assertCleanWorkspace()
  const revision = head ? candidate : workingRevision()
  return makePlan({
    entries,
    units: checked.units,
    budgets: readBudgets(baseline),
    files: changed,
    ids,
    checks,
    full,
    scheduled,
    identity: {
      baseline,
      candidate,
      revision,
      registry: digest(entries),
      selector: digest(
        ['select.mjs', 'validate.mjs', 'registry.mjs', 'system.mjs', 'seed-run.ts'].map((file) =>
          digest(readFileSync(new URL(file, import.meta.url))),
        ),
      ),
    },
  })
}

export const argumentsForPlan = {
  base: { type: 'string' },
  head: { type: 'string' },
  file: { type: 'string', multiple: true, default: [] },
  check: { type: 'string', multiple: true, default: [] },
  full: { type: 'boolean', default: false },
  scheduled: { type: 'boolean', default: false },
}

if (import.meta.main) {
  const { values, positionals } = parseArgs({ options: argumentsForPlan, allowPositionals: true })
  console.log(
    JSON.stringify(
      createPlan({
        ...values,
        ids: positionals,
        checks: values.check,
        files: values.file,
      }),
      null,
      2,
    ),
  )
}
