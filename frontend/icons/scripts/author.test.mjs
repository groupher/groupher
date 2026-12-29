import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { cp, mkdir, mkdtemp, readFile, rename, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'

import { applySite, findSite } from './author.mjs'
import { buildSite, digest, packageRoot, readInputs } from './generate-site.mjs'
import { runWrite } from './transaction.mjs'

async function fixture(t) {
  const directory = await mkdtemp(join(tmpdir(), 'groupher-icons-'))
  t.after(() => rm(directory, { recursive: true, force: true }))
  for (const path of ['site', 'generated']) {
    await cp(join(packageRoot, path), join(directory, path), { recursive: true })
  }
  return { directory, state: join(directory, 'state') }
}

const proposal = (expectedVersion, name, source = 'plus') => ({
  expectedVersion,
  entry: { name, category: 'actions', description: `为测试添加 ${name}`, keywords: [name] },
  mappings: { phosphor: source },
})

test('semantic search supports scenario-specific names and shared sources', async () => {
  const { catalog } = await readInputs()
  const names = (query) => findSite(catalog, query).map(({ name }) => name)
  assert.deepEqual(names('关闭'), ['Close'])
  assert.deepEqual(names('user-plus'), ['AddMember', 'InviteMember'])
  assert.ok(names('plus').includes('Create'))
  assert.ok(names('plus').includes('Plus'))
  assert.deepEqual(names('方向'), ['ArrowRight'])
})

test('concurrent same-name writes reject stale version and then reuse the existing icon', async (t) => {
  const options = await fixture(t)
  const { version } = await readInputs(options.directory)
  const candidate = proposal(version, 'CreateWorkspace')
  const results = await Promise.allSettled([
    applySite(candidate, options),
    applySite(candidate, options),
  ])
  assert.equal(results.filter(({ status }) => status === 'fulfilled').length, 1)
  assert.match(results.find(({ status }) => status === 'rejected').reason.message, /changed/)
  const inputs = await readInputs(options.directory)
  assert.deepEqual(
    findSite(inputs.catalog, 'CreateWorkspace').map(({ name }) => name),
    ['CreateWorkspace'],
  )
  assert.equal(
    (await applySite({ ...candidate, expectedVersion: inputs.version }, options)).status,
    'reuse',
  )
})

test('distinct writers retry using latest inputs and preserve prior geometry and additions', async (t) => {
  const options = await fixture(t)
  const first = await readInputs(options.directory)
  const names = ['CreateWorkspace', 'CreateProject']
  const results = await Promise.allSettled(
    names.map((name) => applySite(proposal(first.version, name), options)),
  )
  const failed = names[results.findIndex(({ status }) => status === 'rejected')]
  let current = await readInputs(options.directory)
  await applySite(proposal(current.version, failed), options)
  current = await readInputs(options.directory)
  for (const name of names) assert.equal(findSite(current.catalog, name).length, 1)
  const { generated } = await buildSite(current.catalog, current.config.provider)
  await runWrite(
    ({ publish }) => publish({ generated, version: current.version, check: true }),
    options,
  )
  const invalid = proposal(current.version, 'MissingIcon', 'imaginary-source')
  await assert.rejects(applySite(invalid, options), /Missing phosphor assets/)
  assert.equal((await readInputs(options.directory)).version, current.version)
  await runWrite(
    ({ publish }) => publish({ generated, version: current.version, check: true }),
    options,
  )
})

test('adds state pairs together, fills a missing provider and refuses conflicts', async (t) => {
  const options = await fixture(t)
  const first = await readInputs(options.directory)
  const entries = [
    { ...proposal(first.version, 'SaveView', 'bookmark-simple') },
    { ...proposal(first.version, 'SavedView', 'bookmark-simple:fill') },
  ]
  entries[0].entry.pair = 'SavedView'
  entries[1].entry.pair = 'SaveView'
  entries[1].entry.filled = true
  const result = await applySite({ expectedVersion: first.version, entries }, options)
  assert.equal(result.status, 'added')
  const completion = {
    expectedVersion: result.version,
    entry: entries[0].entry,
    mappings: { lucide: 'bookmark' },
  }
  const update = await applySite(completion, options)
  assert.equal(update.status, 'updated')
  const conflict = {
    ...completion,
    expectedVersion: update.version,
    mappings: { lucide: 'archive' },
  }
  await assert.rejects(applySite(conflict, options), /source conflicts/)
  const current = await readInputs(options.directory)
  assert.equal(current.catalog.providers.lucide.SaveView, 'bookmark')
})

test('a stale proposal from before an external catalog edit cannot overwrite that edit', async (t) => {
  const options = await fixture(t)
  const first = await readInputs(options.directory)
  first.catalog.entries[0].keywords.push('最新同义词')
  await writeFile(join(options.directory, 'site/catalog.json'), JSON.stringify(first.catalog))
  await assert.rejects(applySite(proposal(first.version, 'CreateWorkspace'), options), /changed/)
  assert.equal(findSite((await readInputs(options.directory)).catalog, '最新同义词').length, 1)
})

test('an interrupted multi-file publication restores the previous generation', async (t) => {
  const options = await fixture(t)
  const { catalog, config, version } = await readInputs(options.directory)
  const { generated } = await buildSite(catalog, config.provider)
  catalog.entries.push(proposal(version, 'CreateWorkspace').entry)
  catalog.providers.phosphor.CreateWorkspace = 'plus'
  const candidate = await buildSite(catalog, config.provider)
  const active = join(options.state, 'active')
  const target = join(options.directory, 'generated')
  await mkdir(active, { recursive: true })
  const newCatalog = JSON.stringify(catalog)
  const previousConfig = await readFile(join(options.directory, 'site/config.json'), 'utf8')
  await writeFile(
    join(active, 'journal.json'),
    JSON.stringify({
      oldVersion: version,
      newVersion: digest(JSON.stringify([newCatalog, previousConfig])),
      replaceCatalog: true,
      oldFiles: [...generated],
      newFiles: [...candidate.generated],
    }),
  )
  await rename(target, join(active, 'previous'))
  await runWrite(({ publish }) => publish({ generated, version, check: true }), options)
  assert.equal((await readInputs(options.directory)).version, version)
  await assert.rejects(readFile(join(active, 'journal.json')), { code: 'ENOENT' })
})

test('a killed process releases the stale workspace lock without stealing a live lock', async (t) => {
  const options = await fixture(t)
  const transaction = new URL('./transaction.mjs', import.meta.url)
  const child = spawn(
    process.execPath,
    [
      '--input-type=module',
      '-e',
      `
    import { withWriteLock } from ${JSON.stringify(transaction.href)}
    await withWriteLock(${JSON.stringify(options.state)}, async () => {
      console.log('locked')
      return new Promise(() => setInterval(() => {}, 1000))
    })
  `,
    ],
    { stdio: ['ignore', 'pipe', 'inherit'] },
  )
  const exited = once(child, 'exit')
  t.after(() => child.kill('SIGKILL'))
  await once(child.stdout, 'data')
  let entered = false
  const next = runWrite(() => {
    entered = true
  }, options)
  await new Promise((resolve) => setTimeout(resolve, 250))
  assert.equal(entered, false)
  child.kill('SIGKILL')
  await exited
  await next
  assert.equal(entered, true)
})
