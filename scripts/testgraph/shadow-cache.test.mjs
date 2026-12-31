import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { readShadowCache as read, writeShadowCache as write } from './shadow-cache.mjs'
const report = { analysisUs: 10, results: { Full: { target: 'Full', consumers: {} } } }
function setup(t) {
  const root = mkdtempSync(join(tmpdir(), 'shadow-cache-unit-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))
  const binding = {
    api: join(root, 'backend/api'),
    version: 'version',
    analyzerDigest: 'analyzer',
    baseCommit: 'commit',
    targets: ['Full'],
  }
  return { root, binding, directory: join(root, '.playwright/testgraph/shadow-cache') }
}
const current = (b) => ({
  ...b,
  head: 'head',
  workspaceDigest: 'workspace',
  candidateCommit: 'candidate',
  snapshotFilesDigest: 'files',
  changedDigest: 'changed',
  nativeInventoryDigest: 'native',
})

test('cold read does not create files; exact baseline hit survives another process', (t) => {
  const f = setup(t)
  assert.deepEqual(read(f.root, 'baseline', f.binding), { state: 'miss', value: null })
  assert.equal(existsSync(join(f.root, '.playwright')), false)
  const value = { report, archiveDigest: 'archive' }
  assert.equal(write(f.root, 'baseline', f.binding, value), 'written')
  assert.deepEqual(read(f.root, 'baseline', f.binding), { state: 'hit', value })
  const code = `import {readShadowCache} from ${JSON.stringify(new URL('./shadow-cache.mjs', import.meta.url).href)}; console.log(JSON.stringify(readShadowCache(process.argv[1],'baseline',JSON.parse(process.argv[2]))))`
  const result = JSON.parse(
    execFileSync(
      process.execPath,
      ['--input-type=module', '-e', code, f.root, JSON.stringify(f.binding)],
      { encoding: 'utf8' },
    ),
  )
  assert.deepEqual(result, { state: 'hit', value })
})
test('all current inputs and extra binding fields affect cache identity', (t) => {
  const f = setup(t),
    binding = current(f.binding),
    value = { report }
  assert.equal(write(f.root, 'current', binding, value), 'written')
  for (const field of Object.keys(binding).filter((k) => k !== 'api')) {
    const changed = { ...binding, [field]: field === 'targets' ? ['Different'] : 'different' }
    assert.equal(read(f.root, 'current', changed).state, 'miss', field)
  }
  assert.equal(read(f.root, 'current', { ...binding, newField: 'new' }).state, 'miss')
  const original = process.env.LANG
  try {
    process.env.LANG = 'cache-test-different'
    assert.equal(read(f.root, 'current', binding).state, 'miss')
  } finally {
    if (original === undefined) delete process.env.LANG
    else process.env.LANG = original
  }
  assert.equal(read(f.root, 'current', binding).state, 'hit')
})
test('malformed bindings and values are refused without cache writes', (t) => {
  const f = setup(t)
  assert.equal(write(f.root, '../bad', f.binding, { report }), 'invalid')
  assert.equal(write(f.root, 'current', f.binding, { report }), 'invalid')
  assert.equal(write(f.root, 'baseline', f.binding, { report }), 'invalid')
  assert.equal(
    write(f.root, 'baseline', { ...f.binding, api: '/outside' }, { report, archiveDigest: 'a' }),
    'invalid',
  )
  assert.equal(
    write(
      f.root,
      'baseline',
      { ...f.binding, targets: ['Full', 'Full'] },
      { report, archiveDigest: 'a' },
    ),
    'invalid',
  )
  assert.equal(existsSync(f.directory), false)
})
test('pollution, truncated JSON, replaced binding and oversize entry never hit', (t) => {
  const f = setup(t),
    value = { report, archiveDigest: 'a' }
  write(f.root, 'baseline', f.binding, value)
  const path = join(
    f.directory,
    readdirSync(f.directory).find((p) => p.endsWith('.json')),
  )
  const original = readFileSync(path, 'utf8')
  for (const data of [
    '{broken',
    '{}',
    original.replace('archiveDigest":"a', 'archiveDigest":"b'),
  ]) {
    writeFileSync(path, data)
    assert.deepEqual(read(f.root, 'baseline', f.binding), { state: 'invalid', value: null })
  }
  writeFileSync(path, 'x'.repeat(8 * 1024 * 1024 + 1))
  assert.equal(read(f.root, 'baseline', f.binding).state, 'invalid')
  assert.equal(
    write(f.root, 'baseline', f.binding, { ...value, large: 'x'.repeat(8 * 1024 * 1024) }),
    'invalid',
  )
})
test('exclusive writer lock prevents readers/writers; caller lock is preserved', (t) => {
  const f = setup(t),
    value = { report, archiveDigest: 'a' }
  write(f.root, 'baseline', f.binding, value)
  mkdirSync(join(f.directory, '.lock'))
  assert.equal(read(f.root, 'baseline', f.binding).state, 'unavailable')
  assert.equal(write(f.root, 'baseline', f.binding, value), 'unavailable')
  assert.equal(existsSync(join(f.directory, '.lock')), true)
})
test('symlink directories and entries cannot escape cache boundary', (t) => {
  const f = setup(t),
    other = setup(t)
  symlinkSync(other.root, join(f.root, '.playwright'))
  assert.equal(write(f.root, 'baseline', f.binding, { report, archiveDigest: 'a' }), 'invalid')
  assert.deepEqual(readdirSync(other.root), [])
  const g = setup(t)
  write(g.root, 'baseline', g.binding, { report, archiveDigest: 'a' })
  const entry = join(
    g.directory,
    readdirSync(g.directory).find((p) => p.endsWith('.json')),
  )
  rmSync(entry)
  symlinkSync(join(other.root, 'absent'), entry)
  assert.equal(read(g.root, 'baseline', g.binding).state, 'invalid')
  assert.equal(write(g.root, 'baseline', g.binding, { report, archiveDigest: 'a' }), 'invalid')
})
test('capacity eviction is limited to owned entries; unknown files remain', (t) => {
  const f = setup(t),
    value = { report, archiveDigest: 'a' }
  write(f.root, 'baseline', f.binding, value)
  writeFileSync(join(f.directory, 'user-note.txt'), 'preserve')
  for (let i = 0; i < 130; i++)
    assert.equal(write(f.root, 'baseline', { ...f.binding, sequence: i }, value), 'written')
  assert.equal(readdirSync(f.directory).filter((p) => p.endsWith('.json')).length, 128)
  assert.equal(readFileSync(join(f.directory, 'user-note.txt'), 'utf8'), 'preserve')
  assert.equal(read(f.root, 'baseline', { ...f.binding, sequence: 129 }).state, 'hit')
  assert.equal(read(f.root, 'baseline', { ...f.binding, sequence: 0 }).state, 'miss')
  assert.deepEqual(
    readdirSync(f.directory).filter((p) => p.startsWith('.')),
    [],
  )
})
