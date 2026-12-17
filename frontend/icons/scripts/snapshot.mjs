import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { readFileSync, readlinkSync, lstatSync } from 'node:fs'
import path from 'node:path'

function normalize(value) {
  if (Array.isArray(value)) return value.map(normalize)
  if (value !== null && typeof value === 'object') {
    return Object.fromEntries(
      Object.keys(value)
        .sort()
        .map((key) => [key, normalize(value[key])]),
    )
  }
  return value
}

export const contentHash = (value) => createHash('sha256').update(value).digest('hex')
export const stableHash = (value) => contentHash(JSON.stringify(normalize(value)))

const excludedOutput =
  /(?:^|\/)(?:node_modules|dist|coverage|\.playwright|\.cache|\.vite|\.nitro|\.output|\.next)(?:\/|$)|(?:^|\/)(?:usage|bundle|coverage)-report\.json$/

/** Scope shared by reports. Each tool may add its own inputs independently. */
export function isSnapshotSource(file) {
  const reportTool =
    /^frontend\/icons\/scripts\//.test(file) &&
    !/^frontend\/icons\/scripts\/(?:(?:generate-iconhub|sync-iconhub|generate-site|generate-native|logo-svg|transaction|react-icons(?:-vite)?|usage-ast|bundle-distribution)\.mjs|(?:site-build|logo-assets)\.ts)$/.test(
      file,
    )
  return (
    !reportTool &&
    /^(?:(?:frontend|packages|contracts|infra|scripts|config|patches|\.github\/workflows)\/|(?:package\.json|pnpm-lock\.yaml|pnpm-workspace\.yaml|tsconfig(?:\.\w+)?\.json|\.npmrc|\.node-version|\.tool-versions)$)/.test(
      file,
    )
  )
}

export function captureSnapshot(root) {
  const git = (...args) =>
    execFileSync('git', args, { cwd: root, encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 })
  const split = (output) => output.split('\0').filter(Boolean)
  const present = split(git('ls-files', '-z', '--cached', '--others', '--exclude-standard'))
  // ls-files omits a staged deletion. Include both kinds of deletion in the input.
  const removed = split(git('diff', '--no-renames', '--diff-filter=D', '--name-only', '-z', 'HEAD'))
  const paths = [...new Set([...present, ...removed])]
    .filter((file) => !excludedOutput.test(file))
    .sort()
  const files = new Map()
  const deleted = new Set()
  for (const file of paths) {
    const filename = path.join(root, file)
    try {
      const stat = lstatSync(filename)
      if (stat.isSymbolicLink()) files.set(file, contentHash('link:' + readlinkSync(filename)))
      else if (stat.isFile()) files.set(file, contentHash(readFileSync(filename)))
    } catch (error) {
      if (error.code !== 'ENOENT' && error.code !== 'ENOTDIR') throw error
      deleted.add(file)
    }
  }
  const snapshot = { commit: git('rev-parse', 'HEAD').trim(), files, deleted }
  // A snapshot describes current contents. Deletions are tracked in input records
  // without changing the identity when the same staged worktree is committed.
  return { ...snapshot, snapshotId: sourceSnapshotId(files) }
}

export function sourceSnapshotId(files) {
  return stableHash(
    entriesFor({ files }, isSnapshotSource).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)),
  )
}

function entriesFor(snapshot, include) {
  return [...snapshot.files].filter(([file]) => include(file))
}

export function reportMetadata(
  snapshot,
  {
    toolVersion,
    inputPaths = isSnapshotSource,
    extraInputs = null,
    conditions,
    experiment,
    upstream = [],
    schemaVersion = 1,
  },
) {
  const entries = entriesFor(snapshot, inputPaths)
  return {
    schemaVersion,
    toolVersion,
    generatedAt: new Date().toISOString(),
    commit: snapshot.commit,
    snapshotId: snapshot.snapshotId,
    inputHash: stableHash({ entries, extraInputs }),
    inputScope: { files: entries.length, deleted: [...snapshot.deleted].filter(inputPaths) },
    ...(conditions !== undefined && { comparisonHash: stableHash(conditions), conditions }),
    ...(experiment !== undefined && { experiment }),
    upstream,
  }
}
