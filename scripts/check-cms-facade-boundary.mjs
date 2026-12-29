import { existsSync, readFileSync, readdirSync } from 'node:fs'
import path from 'node:path'
import process from 'node:process'
import { fileURLToPath } from 'node:url'
import { maskElixir } from './check-cms-context-module-boundary.mjs'

const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const cmsRoot = path.join(repoRoot, 'backend', 'api', 'lib', 'groupher_server', 'cms')
const rootFacadeFile = 'backend/api/lib/groupher_server/cms.ex'

/** Canonical product facades covered by the focused Phase 2/3 audit. */
export const facadeFiles = [
  'articles.ex',
  'comments.ex',
  'communities.ex',
  'docs.ex',
  'tickets.ex',
  'review.ex',
  'assets.ex',
  'press.ex',
  'wallpaper.ex',
  'snapshot.ex',
  'front_desk.ex',
]

/** Concrete commands that must remain behind a product facade. */
export const commandFiles = [
  'doc_tree/commands/begin_edit.ex',
  'doc_tree/commands/release_queue.ex',
  'doc_tree/commands/restore_snapshot.ex',
  'review/commands/apply_result.ex',
  'tickets/commands/add_case_member.ex',
  'tickets/commands/add_case_worker.ex',
  'tickets/commands/add_update.ex',
  'tickets/commands/create_case.ex',
  'tickets/commands/create_from_post.ex',
  'tickets/commands/create_worker.ex',
  'tickets/commands/ensure_draft.ex',
  'tickets/commands/link_source.ex',
  'tickets/commands/move.ex',
  'tickets/commands/move_to_draft.ex',
  'tickets/commands/publish.ex',
  'tickets/commands/remove_case_member.ex',
  'tickets/commands/save_draft.ex',
  'tickets/commands/set_assignees.ex',
  'tickets/commands/set_facets.ex',
  'tickets/commands/set_tags.ex',
  'tickets/commands/transition.ex',
  'tickets/commands/unlink_source.ex',
  'tickets/commands/update.ex',
]

/** Reports persistence, effect, and shared-command dependencies in a facade source. */
export const facadeBoundaryFindings = (source) => {
  const findings = []
  const rules = [
    ['Repo access is forbidden in product facades', /\b(?:alias|import|require)\s+(?:GroupherServer\.)?Repo\b|\bRepo\.[a-z_]/],
    ['Ecto query/transaction access is forbidden in product facades', /\b(?:Ecto\.Query|Repo\.transaction|Ecto\.Multi)\b/],
    ['external effect access is forbidden in product facades', /\b(?:HTTPoison|Req|Tesla|Finch|Cachex|Nebulex)\b/],
    ['facades must not construct shared CMS commands', /%\s*(?:GroupherServer\.)?CMS\.Command\s*\{/],
  ]

  source.split('\n').forEach((line, index) => {
    const code = line.replace(/#.*/, '')
    for (const [message, pattern] of rules) {
      if (pattern.test(code)) findings.push({ line: index + 1, message, source: line.trim() })
    }
  })

  return findings
}

/** Passport also checks private helpers, including after extraction from CMS. */
export const facadeNamingFindings = (source, { passport = false, facade = true } = {}) => {
  const declaration = /^[ \t]*(def|defp|defdelegate|defmacro|defmacrop)\s+((get_|load_)[\w!?]*)/gm
  const findings = []
  for (const match of maskElixir(source).matchAll(declaration)) {
    if (!passport && ['defp', 'defmacrop'].includes(match[1])) continue
    if (!passport && !facade && match[3] === 'load_') continue
    findings.push({
      line: source.slice(0, match.index).split('\n').length,
      message: `函数名禁止 ${match[3]} 前缀，请使用资源名或表达职责的动词`,
      source: match[2],
    })
  }
  return findings
}

/** Lists every Elixir source under the CMS tree, including nested owner modules. */
export const cmsSourceFiles = (root = cmsRoot) => {
  const files = []
  const walk = (directory) => {
    for (const entry of readdirSync(directory, { withFileTypes: true })) {
      const absolute = path.join(directory, entry.name)
      if (entry.isDirectory()) walk(absolute)
      else if (entry.name.endsWith('.ex')) files.push(absolute)
    }
  }
  walk(root)
  return files.sort()
}

/** Reports forbidden public get_ names in nested CMS modules, relative to the CMS root. */
export const cmsNamingViolations = (root = cmsRoot) =>
  cmsSourceFiles(root).flatMap((absolute) => {
    const file = path.relative(root, absolute).split(path.sep).join('/')
    return facadeNamingFindings(readFileSync(absolute, 'utf8'), {
      passport: file === 'passport.ex' || file.startsWith('passport/'),
      facade: facadeFiles.includes(file),
    }).map((finding) => ({
      ...finding,
      file,
    }))
  })

function standalonePassportNamingViolations() {
  const root = path.join(path.dirname(cmsRoot), 'passport')
  const files = existsSync(root) ? cmsSourceFiles(root) : []
  if (existsSync(root + '.ex')) files.push(root + '.ex')

  return files.flatMap((file) =>
    facadeNamingFindings(readFileSync(file, 'utf8'), { passport: true }).map((finding) => ({
      ...finding,
      file: path.relative(repoRoot, file),
    })),
  )
}

/** Verifies the command directory manifest and each command's public execute entrypoint. */
export const commandManifestFindings = (root = cmsRoot) => {
  const findings = []
  for (const relative of commandFiles) {
    const absolute = path.join(root, relative)
    if (!existsSync(absolute)) {
      findings.push({ file: relative, message: 'required concrete command is missing' })
      continue
    }

    const source = readFileSync(absolute, 'utf8')
    if (!/\bdef\s+execute\s*\(/.test(source)) {
      findings.push({ file: relative, message: 'concrete command must expose execute/...' })
    }
  }
  return findings
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const violations = facadeFiles.flatMap((relative) => {
    const absolute = path.join(cmsRoot, relative)
    return facadeBoundaryFindings(readFileSync(absolute, 'utf8')).map((finding) => ({
      ...finding,
      file: path.join('backend/api/lib/groupher_server/cms', relative),
    }))
  })
  const namingViolations = [
    ...facadeNamingFindings(readFileSync(path.join(repoRoot, rootFacadeFile), 'utf8')).map(
      (finding) => ({ ...finding, file: rootFacadeFile }),
    ),
    ...standalonePassportNamingViolations(),
    ...cmsNamingViolations().map(({ file, ...finding }) => ({
      ...finding,
      file: path.posix.join('backend/api/lib/groupher_server/cms', file),
    })),
  ]
  const manifestViolations = commandManifestFindings()

  if (violations.length > 0 || namingViolations.length > 0 || manifestViolations.length > 0) {
    const messages = [
      ...[...violations, ...namingViolations].map(
        ({ file, line, message, source }) => `- ${file}:${line}: ${message}: ${source}`,
      ),
      ...manifestViolations.map(({ file, message }) => `- backend/api/lib/groupher_server/cms/${file}: ${message}`),
    ]
    console.error(`CMS facade boundary violations found:\n${messages.join('\n')}`)
    process.exit(1)
  }

  console.log(`CMS facade boundary is clean across ${facadeFiles.length} facades and ${commandFiles.length} commands.`)
}
