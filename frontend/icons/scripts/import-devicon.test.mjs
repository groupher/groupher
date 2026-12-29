import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { mkdir, mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'

import { importDevicon, publishDevicon } from './import-devicon.mjs'

const svg = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="M0 0"/></svg>\n'
const digest = (bytes, algorithm, encoding) => createHash(algorithm).update(bytes).digest(encoding)

async function fixture(t) {
  const root = await mkdtemp(join(tmpdir(), 'devicon-refresh-test-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const providers = join(root, 'providers')
  const assets = join(providers, 'devicon')
  const notice = join(providers, 'licenses/Devicon.txt')
  await mkdir(assets, { recursive: true })
  await mkdir(join(providers, 'licenses'))
  await writeFile(join(assets, 'previous-original.svg'), 'prior SVG')
  await writeFile(notice, 'prior license')
  return { root, providers, assets, notice }
}

test('refresh replaces a populated Devicon snapshot and license together', async (t) => {
  const { root, providers, assets, notice } = await fixture(t)
  const archive = join(root, 'devicon.tgz')
  const historical = join(root, 'framermotion.svg')
  await mkdir(join(root, 'package/icons/github'), { recursive: true })
  await writeFile(join(root, 'package/icons/github/github-original.svg'), svg)
  await writeFile(join(root, 'package/LICENSE'), 'new license')
  await writeFile(historical, svg)
  execFileSync('tar', ['-czf', archive, '-C', root, 'package'])
  await writeFile(
    join(providers, 'catalog.json'),
    JSON.stringify({
      devicon: {
        notice: 'licenses/Devicon.txt',
        integrity: 'sha512-' + digest(await readFile(archive), 'sha512', 'base64'),
        historical: { framermotion: { sha256: digest(svg, 'sha256', 'hex') } },
      },
    }),
  )
  await importDevicon(archive, historical, {
    providers,
    state: join(root, 'state'),
    names: ['github', 'framermotion'],
  })
  assert.deepEqual((await readdir(assets)).sort(), [
    'framermotion-original.svg',
    'github-original.svg',
  ])
  assert.equal(await readFile(join(assets, 'github-original.svg'), 'utf8'), svg)
  assert.equal(await readFile(notice, 'utf8'), 'new license')
  assert.deepEqual((await readdir(providers)).sort(), ['catalog.json', 'devicon', 'licenses'])
})

test('failure installing the staged license restores prior assets and notice', async (t) => {
  const { root, assets, notice } = await fixture(t)
  const staged = join(root, 'staging')
  await mkdir(join(staged, 'devicon'), { recursive: true })
  await writeFile(join(staged, 'devicon/new-original.svg'), svg)

  await assert.rejects(publishDevicon(staged, assets, notice), { code: 'ENOENT' })
  assert.deepEqual(await readdir(assets), ['previous-original.svg'])
  assert.equal(await readFile(join(assets, 'previous-original.svg'), 'utf8'), 'prior SVG')
  assert.equal(await readFile(notice, 'utf8'), 'prior license')
})
