import { execFileSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import {
  mkdir,
  mkdtemp,
  readFile,
  readdir,
  rename,
  rm,
  rmdir,
  unlink,
  writeFile,
} from 'node:fs/promises'
import { dirname, join } from 'node:path'
import { setTimeout } from 'node:timers/promises'

import { digest, packageRoot, readInputs } from './generate-site.mjs'

const defaultState = join(packageRoot, '../../.playwright/icons-write')

function processIdentity(pid) {
  try {
    return execFileSync('ps', ['-o', 'lstart=', '-p', String(pid)], {
      encoding: 'utf8',
      env: { ...process.env, LC_ALL: 'C', TZ: 'UTC' },
      stdio: ['ignore', 'pipe', 'ignore'],
    }).trim()
  } catch (error) {
    if (error.status === 1) return null
    throw error
  }
}

async function removeHolder(lock, holderName) {
  await unlink(join(lock, holderName)).catch((error) => {
    if (error.code !== 'ENOENT') throw error
  })
  await rmdir(lock).catch((error) => {
    if (!['ENOENT', 'ENOTEMPTY', 'EEXIST'].includes(error.code)) throw error
  })
}

export async function withWriteLock(state, action) {
  await mkdir(state, { recursive: true })
  const pending = await mkdtemp(join(state, 'claim-'))
  const holder = `${process.pid}-${randomUUID()}.json`
  const lock = join(state, 'lock')
  await writeFile(
    join(pending, holder),
    JSON.stringify({ pid: process.pid, started: processIdentity(process.pid) }),
  )
  let acquired = false
  try {
    for (let attempt = 0; attempt < 300; attempt++) {
      try {
        // A complete nonempty directory becomes visible in one operation.
        await rename(pending, lock)
        acquired = true
        break
      } catch (error) {
        if (!['EEXIST', 'ENOTEMPTY'].includes(error.code)) throw error
      }
      const [current] = await readdir(lock).catch((error) => {
        if (error.code === 'ENOENT') return []
        throw error
      })
      if (!current) {
        await rmdir(lock).catch((error) => {
          if (!['ENOENT', 'ENOTEMPTY', 'EEXIST'].includes(error.code)) throw error
        })
        continue
      }
      const owner = await readFile(join(lock, current), 'utf8').catch((error) => {
        if (error.code === 'ENOENT') return null
        throw error
      })
      if (owner) {
        const { pid, started } = JSON.parse(owner)
        if (!started) throw new Error('Could not identify icons writer')
        if (processIdentity(pid) !== started) {
          await removeHolder(lock, current)
          continue
        }
      }
      await setTimeout(100)
    }
    if (!acquired) throw new Error('Timed out waiting for the workspace icons writer')
    return await action()
  } finally {
    if (acquired) await removeHolder(lock, holder)
    else await rm(pending, { recursive: true, force: true })
  }
}

async function tree(directory) {
  const files = new Map()
  async function visit(relative) {
    const items = await readdir(join(directory, relative), { withFileTypes: true }).catch(
      (error) => {
        if (!relative && error.code === 'ENOENT') return []
        throw error
      },
    )
    for (const item of items) {
      const path = relative ? `${relative}/${item.name}` : item.name
      if (item.isDirectory()) await visit(path)
      else if (item.isFile()) files.set(path, await readFile(join(directory, path), 'utf8'))
      else throw new Error(`Unexpected generated entry: ${path}`)
    }
  }
  await visit('')
  return files
}

function equal(left, right) {
  return left.size === right.size && [...left].every(([path, value]) => right.get(path) === value)
}

async function writeTree(directory, files) {
  await mkdir(directory, { recursive: true })
  for (const [path, value] of files) {
    const target = join(directory, path)
    await mkdir(dirname(target), { recursive: true })
    await writeFile(target, value)
  }
}

async function recover(state, directory) {
  const active = join(state, 'active')
  const journal = await readFile(join(active, 'journal.json'), 'utf8').catch((error) => {
    if (error.code === 'ENOENT') return null
    throw error
  })
  if (!journal) return

  const { oldVersion, newVersion, replaceCatalog, oldFiles, newFiles } = JSON.parse(journal)
  const { version } = await readInputs(directory)
  const target = join(directory, 'site/generated')
  const actual = await tree(target)
  const previous = new Map(oldFiles)
  const candidate = new Map(newFiles)
  if (replaceCatalog && version === newVersion && equal(actual, candidate)) {
    await rm(active, { recursive: true })
    return
  }
  if (!equal(actual, previous) && !equal(actual, candidate) && actual.size !== 0) {
    throw new Error(
      'External generated file edit during interrupted publication; recovery data retained',
    )
  }
  if (!equal(actual, previous)) {
    await rm(target, { recursive: true, force: true })
    if (previous.size) {
      const restore = await mkdtemp(join(state, 'restore-'))
      await writeTree(restore, previous)
      await rename(restore, target)
    }
  }
  await rm(active, { recursive: true })
  if (version !== oldVersion) {
    throw new Error('External catalog edit preserved; previous generated files restored')
  }
}

export async function runWrite(action, { state = defaultState, directory = packageRoot } = {}) {
  return withWriteLock(state, async () => {
    await recover(state, directory)
    return action({
      inputs: await readInputs(directory),
      publish: (options) => publish({ ...options, state, directory }),
    })
  })
}

async function publish({ generated, catalog, version, check = false, state, directory }) {
  const inputs = await readInputs(directory)
  if (version !== inputs.version)
    throw new Error('Icons inputs changed; re-scan and re-evaluate the candidate')
  const target = join(directory, 'site/generated')
  const previous = await tree(target)
  if (check) {
    if (!equal(previous, generated)) throw new Error('Generated site icons are stale')
    return
  }
  const catalogText = catalog && `${JSON.stringify(catalog, null, 2)}\n`
  if (!catalogText && equal(previous, generated)) return
  const staging = await mkdtemp(join(state, 'stage-'))
  const active = join(state, 'active')
  try {
    await writeTree(join(staging, 'next'), generated)
    if (catalogText) await writeFile(join(staging, 'catalog.json'), catalogText)
    const configText = await readFile(join(directory, 'site/config.json'), 'utf8')
    const newVersion = digest(JSON.stringify([catalogText, configText]))
    await writeFile(
      join(staging, 'journal.json'),
      JSON.stringify({
        oldVersion: version,
        newVersion,
        replaceCatalog: Boolean(catalogText),
        oldFiles: [...previous],
        newFiles: [...generated],
      }),
    )
    if ((await readInputs(directory)).version !== version || !equal(await tree(target), previous)) {
      throw new Error(
        'Icons inputs changed during generation; re-scan and re-evaluate the candidate',
      )
    }
    await rename(staging, active)
    await rename(target, join(active, 'previous')).catch((error) => {
      if (error.code !== 'ENOENT') throw error
    })
    await rename(join(active, 'next'), target)
    if (catalogText)
      await rename(join(active, 'catalog.json'), join(directory, 'site/catalog.json'))
    // Rename the journal out before deleting its files so a kill during cleanup
    // always leaves a complete recovery record or a finalized publication.
    await rename(active, staging)
  } catch (error) {
    await recover(state, directory)
    throw error
  } finally {
    await rm(staging, { recursive: true, force: true })
  }
}

export async function publishGenerated({ generated, check, version }) {
  await runWrite(({ inputs, publish }) =>
    publish({ generated, check, version: version ?? inputs.version }),
  )
}
