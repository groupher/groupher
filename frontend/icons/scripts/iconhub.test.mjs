import assert from 'node:assert/strict'
import { existsSync, readFileSync, readdirSync } from 'node:fs'
import { test } from 'node:test'

import { DEV_LOGOS, getDevLogoFilePath, getDevLogoSrc } from '../iconhub/dev.ts'
import {
  getIconFilePath,
  getIconProviderLogoPath,
  getIconSpriteHref,
  getIconSymbolId,
  PROVIDERS,
} from '../iconhub/paths.ts'

test('preserve distinct provider URLs and symbol IDs for the same saved icon name', () => {
  const name = 'file-text'
  for (const provider of ['phosphor', 'lucide']) {
    assert.equal(getIconFilePath(provider, name), `/icons/${provider}/file-text.svg`)
    assert.equal(getIconSymbolId(provider, name), `${provider}-file-text`)
    assert.equal(
      getIconSpriteHref(provider, name),
      `/icons/${provider}.sprite.svg#${provider}-file-text`,
    )
    assert.ok(existsSync(new URL(`../raw/${provider}/file-text.svg`, import.meta.url)))
  }
  assert.notEqual(getIconFilePath('phosphor', name), getIconFilePath('lucide', name))
})

test('Devicon selections and their serialized names are independent of fixed logos', () => {
  assert.ok(DEV_LOGOS.includes('github'))
  assert.ok(DEV_LOGOS.includes('typescript'))
  assert.equal(getDevLogoFilePath('github'), '/icons/devicon/github-original.svg')
  assert.equal(
    getDevLogoSrc('/icons/devicon/github-original.svg'),
    'https://cdn.jsdelivr.net/gh/devicons/devicon@latest/icons/github/github-original.svg',
  )
  assert.equal(
    getDevLogoSrc('/icons/devicon/typescript-original.svg'),
    'https://cdn.jsdelivr.net/gh/devicons/devicon@latest/icons/typescript/typescript-original.svg',
  )
})

test('all configured IconHub providers carry a usable asset and attribution record', () => {
  const providers = JSON.parse(
    readFileSync(new URL('../raw/providers.json', import.meta.url), 'utf8'),
  )
  assert.deepEqual(Object.keys(providers).sort(), [...PROVIDERS].sort())
  for (const provider of PROVIDERS) {
    const record = providers[provider]
    assert.ok(record.version)
    assert.ok(record.license)
    assert.ok(existsSync(new URL(`../raw/${record.notice}`, import.meta.url)))
    assert.ok(
      readdirSync(new URL(`../raw/${provider}`, import.meta.url)).some((name) =>
        name.endsWith('.svg'),
      ),
    )
    assert.equal(getIconProviderLogoPath(provider), `/icons/providers/${provider}.png`)
    assert.ok(existsSync(new URL(`../raw/providers/${provider}.png`, import.meta.url)))
  }
})
