import assert from 'node:assert/strict'
import { mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { test } from 'node:test'

import { replayIconDistribution } from './bundle-distribution.mjs'
import { sha256 } from './bundle-evidence.mjs'

test('replays pinned distribution bytes and refuses missing or changed assets', async (context) => {
  const directory = await mkdtemp(path.join(tmpdir(), 'icons-bundle-distribution-'))
  context.after(() => rm(directory, { recursive: true, force: true }))
  const svg = '<svg/>'
  const file = path.join(directory, 'logos.sprite.svg')
  await writeFile(file, svg)
  const inventory = { '/logos.sprite.svg': sha256(svg) }
  const response = await replayIconDistribution(directory, inventory, '/logos.sprite.svg')
  assert.equal(await response.text(), svg)
  assert.equal(
    (await replayIconDistribution(directory, inventory, '/site/close.svg')).status,
    404,
  )
  await writeFile(file, '<svg id="drift"/>')
  await assert.rejects(
    replayIconDistribution(directory, inventory, '/logos.sprite.svg'),
    /resource changed/,
  )
})
