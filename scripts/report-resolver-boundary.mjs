import { spawnSync } from 'node:child_process'
import { readdirSync, readFileSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

import { resolverBoundaryFindings } from './check-resolver-boundary.mjs'

const root = fileURLToPath(new URL('../', import.meta.url))
const scope = [
  'backend/api/lib/groupher_server_web/resolvers',
  'backend/api/lib/groupher_server_web/schema',
  'backend/api/lib/groupher_server_web/schema.ex',
  'backend/api/lib/helper/gql_schema_suite.ex',
]
const ruleIds = [
  'persistence_access',
  'context_internal_call',
  'callback_target',
  'persistence_shape',
]
const descriptions = {
  persistence_access: 'Move the persistence read behind its owning Context.',
  context_internal_call: 'Use the owning Context root facade.',
  callback_target: 'Route the callback through a public facade or Web resolver.',
  persistence_shape: 'Use a canonical resource or an explicit field projection.',
  link_metadata_owner: 'Use the LinkMetadata facade.',
}

function filesWithin(directory) {
  return readdirSync(path.join(root, directory), { withFileTypes: true }).flatMap((entry) => {
    const relative = path.join(directory, entry.name)
    return entry.isDirectory()
      ? filesWithin(relative)
      : entry.name.endsWith('.ex')
        ? [relative]
        : []
  })
}

/** Parses the supplied Elixir files and returns stable, source-located findings. */
export function scanResolverSources(files) {
  const process = spawnSync(
    'elixir',
    ['scripts/report-resolver-boundary.exs', 'backend/api/.context-registry-v2.json', ...files],
    { cwd: root, encoding: 'utf8', maxBuffer: 8 * 1024 * 1024 },
  )
  if (process.error) throw process.error
  if (process.status !== 0) throw new Error(process.stderr.trim() || 'Elixir parser failed')
  const sources = new Map()
  return JSON.parse(process.stdout)
    .map((entry) => {
      if (!sources.has(entry.path)) {
        sources.set(entry.path, readFileSync(path.resolve(root, entry.path), 'utf8').split('\n'))
      }
      return {
        ...entry,
        source: sources.get(entry.path)[entry.line - 1]?.trim() ?? '',
        message: descriptions[entry.rule],
      }
    })
    .sort(
      (a, b) =>
        a.rule.localeCompare(b.rule) ||
        a.path.localeCompare(b.path) ||
        a.line - b.line ||
        a.column - b.column,
    )
}

/** Checks all matched rule IDs, even when one finding represents several rules. */
export function blocksResolverBoundary(entries, strict) {
  return entries.some(
    (entry) =>
      entry.level === 'finding' &&
      [entry.rule, ...entry.relatedRules].some((rule) => strict.includes(rule)),
  )
}

function main(args) {
  const strict = []
  const files = []
  let json = false
  for (const arg of args) {
    if (arg === '--format=json') json = true
    else if (arg.startsWith('--strict=')) {
      const rule = arg.slice('--strict='.length)
      if (!ruleIds.includes(rule)) throw new Error(`Unknown strict rule: ${rule}`)
      strict.push(rule)
    } else if (arg.startsWith('--file=')) files.push(arg.slice('--file='.length))
    else throw new Error(`Unknown argument: ${arg}`)
  }

  const paths = files.length
    ? files
    : scope.flatMap((entry) => (entry.endsWith('.ex') ? [entry] : filesWithin(entry)))
  const findings = scanResolverSources(paths)
  const legacyFindings = paths
    .filter((file) => file.startsWith(`${scope[0]}/`))
    .reduce(
      (count, file) =>
        count + resolverBoundaryFindings(readFileSync(path.join(root, file), 'utf8')).length,
      0,
    )
  const summary = {
    findings: findings.filter(({ level }) => level === 'finding').length,
    manualReview: findings.filter(({ level }) => level === 'manual_review').length,
    errors: 0,
  }
  if (json) {
    console.log(
      JSON.stringify(
        {
          version: 1,
          scope: files.length ? files : scope,
          files: paths.length,
          strict,
          legacy: { findings: legacyFindings },
          summary,
          findings,
        },
        null,
        2,
      ),
    )
  } else {
    for (const item of findings) {
      console.log(
        `${item.path}:${item.line}:${item.column} [${[item.rule, ...item.relatedRules].join(', ')}] ${item.message} ${item.module ?? ''} ${item.source}`,
      )
    }
    console.log(
      `${paths.length} files, ${summary.findings} findings, ${summary.manualReview} for manual review`,
    )
    console.log(`Existing resolver gate: ${legacyFindings} findings`)
  }
  if (blocksResolverBoundary(findings, strict)) process.exitCode = 1
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  try {
    main(process.argv.slice(2))
  } catch (error) {
    if (process.argv.includes('--format=json')) {
      console.log(JSON.stringify({ version: 1, summary: { errors: 1 }, error: error.message }))
    } else {
      console.error(error.message)
    }
    process.exitCode = 2
  }
}
