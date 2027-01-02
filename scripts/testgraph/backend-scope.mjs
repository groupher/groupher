import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

import { testPath } from './archive.mjs'
import { select } from './backend-selection.mjs'

const api = resolve(import.meta.dirname, '../../backend/api')
const git = (...args) => execFileSync('git', args, { cwd: api, encoding: 'utf8' }).trim()
const ref = (value) => {
  const result = git('rev-parse', '--verify', value + '^{commit}')
  assert.match(result, /^[0-9a-f]{40}$/)
  return result
}

/** 历史业务补丁的消费者对照；只提供独立实验范围，不能缩小正式全量。 */
export function businessScope({ base, head, execution = 'HEAD', sources, targets }) {
  const started = performance.now()
  base = ref(base)
  head = ref(head)
  execution = ref(execution)
  assert(sources.length && targets.length)
  assert(sources.every((file) => /^lib\/.*\.ex$/.test(file) && !file.includes('..')))
  assert(targets.every((target) => /^[\w.]+\.[\w!?]+\/\d+$/.test(target)))
  const changed = git(
    'diff',
    '--relative',
    '--name-only',
    '--no-renames',
    '-z',
    base,
    head,
    '--',
    'lib',
    'test',
    'dev/seed',
  )
    .split('\0')
    .filter(Boolean)
  const identity = sources.map((file) => {
    assert(changed.includes(file), 'business source must change in the supplied range')
    const blob = (tree) => git('rev-parse', tree + ':backend/api/' + file)
    const row = { file, base: blob(base), head: blob(head), execution: blob(execution) }
    assert.equal(
      row.head,
      row.execution,
      'execution business source differs from historical sample',
    )
    return row
  })
  const temp = mkdtempSync(join(tmpdir(), 'testgraph-business-'))
  const analyze = (tree) => {
    const dir = join(temp, tree)
    mkdirSync(dir)
    const archive = execFileSync('git', ['archive', tree, 'lib', 'test', 'dev/seed'], {
      cwd: api,
      maxBuffer: 64 * 1024 * 1024,
    })
    execFileSync('tar', ['-xf', '-', '-C', dir], { input: archive })
    const report = JSON.parse(
      execFileSync('elixir', [join(import.meta.dirname, 'consumers.exs'), ...targets], {
        cwd: dir,
        encoding: 'utf8',
        maxBuffer: 32 * 1024 * 1024,
      }),
    )
    const results = report.results ? Object.values(report.results) : [report]
    return {
      roots: results.map(({ target, rootStatus, roots }) => ({ target, rootStatus, roots })),
      hits: results.flatMap(({ consumers }) =>
        Object.entries(consumers).flatMap(([file, paths]) =>
          paths.filter((path) => targets.includes(path.at(-1))).map((path) => ({ file, path })),
        ),
      ),
    }
  }
  try {
    const files = git('ls-tree', '-r', '--name-only', '-z', execution, '--', 'test', 'dev/seed')
      .split('\0')
      .filter(testPath)
      .sort()
    const known = new Set(files)
    const previous = analyze(base)
    const executed = analyze(execution)
    assert(
      executed.roots.every(({ rootStatus }) => rootStatus === 'present'),
      'execution target signature absent',
    )
    const before = previous.hits.filter(({ file }) => known.has(file))
    const current = executed.hits
    const tests = changed.filter((file) => testPath(file) && known.has(file))
    return {
      base,
      head,
      execution,
      sources: identity,
      changed,
      targets,
      ...select({ before, current, tests, files, targets }),
      analysis: { before: previous.roots, execution: executed.roots },
      targetsWithoutConsumerPaths: targets.filter(
        (target) => ![...before, ...current].some(({ path }) => path.at(-1) === target),
      ),
      removedConsumers: previous.hits.filter(({ file }) => !known.has(file)),
      fullFiles: files.length,
      requiresFull: true,
      fallback: [
        'historical-business-slice-only',
        'unresolved-macros-and-runtime-dispatch',
        'no-negative-proof',
      ],
      preparationMs: Math.round(performance.now() - started),
    }
  } finally {
    rmSync(temp, { recursive: true, force: true })
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [base, head, execution, source, ...targets] = process.argv.slice(2)
  console.log(JSON.stringify(businessScope({ base, head, execution, sources: [source], targets })))
}
