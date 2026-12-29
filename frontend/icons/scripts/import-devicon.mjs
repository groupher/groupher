import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { copyFile, mkdir, mkdtemp, readFile, rename, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

import { DEV_LOGOS } from '../iconhub/dev.ts'
import { inspectLogoSvg } from './logo-svg.mjs'
import { withWriteLock } from './transaction.mjs'

const checksum = (bytes, algorithm, encoding) =>
  createHash(algorithm).update(bytes).digest(encoding)

export async function publishDevicon(staging, assets, notice) {
  const operations = [
    { target: assets, next: join(staging, 'devicon'), backup: join(staging, 'previous-devicon') },
    { target: notice, next: join(staging, 'LICENSE'), backup: join(staging, 'previous-LICENSE') },
  ]
  try {
    for (const operation of operations) {
      try {
        await rename(operation.target, operation.backup)
        operation.backedUp = true
      } catch (error) {
        if (error.code !== 'ENOENT') throw error
      }
      await rename(operation.next, operation.target)
      operation.published = true
    }
  } catch (cause) {
    const failures = await Promise.allSettled(
      operations.map(async (operation) => {
        if (operation.published) await rename(operation.target, operation.next)
        if (operation.backedUp) await rename(operation.backup, operation.target)
      }),
    )
    const errors = failures.flatMap((result) =>
      result.status === 'rejected' ? [result.reason] : [],
    )
    if (errors.length > 0) {
      throw new AggregateError(
        [cause, ...errors],
        `Devicon rollback failed. Backup retained at ${staging}`,
      )
    }
    throw cause
  }
}

export async function importDevicon(
  archive,
  historical,
  {
    providers = fileURLToPath(new URL('../providers/', import.meta.url)),
    state = fileURLToPath(new URL('../../../.playwright/icons-write/', import.meta.url)),
    names = DEV_LOGOS,
  } = {},
) {
  const { devicon: source } = JSON.parse(await readFile(join(providers, 'catalog.json'), 'utf8'))
  if ('sha512-' + checksum(await readFile(archive), 'sha512', 'base64') !== source.integrity) {
    throw new Error('Devicon archive does not match the provider lock')
  }
  const historicalSvg = await readFile(historical, 'utf8')
  if (checksum(historicalSvg, 'sha256', 'hex') !== source.historical.framermotion.sha256) {
    throw new Error('Historical Framer Motion SVG does not match the provider lock')
  }

  const directory = await mkdtemp(join(tmpdir(), 'groupher-devicon-'))
  try {
    execFileSync('tar', ['-xzf', archive, '-C', directory])
    await withWriteLock(state, async () => {
      const staging = await mkdtemp(join(providers, '.devicon-import-'))
      let preserveBackup = false
      try {
        const stagedAssets = join(staging, 'devicon')
        await mkdir(stagedAssets)
        await copyFile(join(directory, 'package/LICENSE'), join(staging, 'LICENSE'))
        for (const name of names) {
          const file = name + '-original.svg'
          const upstream =
            name === 'framermotion'
              ? historicalSvg
              : await readFile(join(directory, 'package/icons', name, file), 'utf8')
          let svg = upstream.replace(/^<\?xml version="1\.0" encoding="UTF-8"\?>\s*/, '')
          if (name === 'vim') svg = svg.replace(' xlink:href="#vim-original-path3620"', '')
          svg = svg.replaceAll('\r\n', '\n').trimEnd() + '\n'
          inspectLogoSvg(svg, file)
          await writeFile(join(stagedAssets, file), svg)
        }
        await publishDevicon(staging, join(providers, 'devicon'), join(providers, source.notice))
      } catch (error) {
        preserveBackup = error instanceof AggregateError
        throw error
      } finally {
        if (!preserveBackup) await rm(staging, { recursive: true, force: true })
      }
    })
  } finally {
    await rm(directory, { recursive: true, force: true })
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [archive, historical] = process.argv.slice(2)
  if (!archive || !historical) {
    throw new Error('Usage: node import-devicon.mjs <archive> <framermotion.svg>')
  }
  await importDevicon(archive, historical)
}
