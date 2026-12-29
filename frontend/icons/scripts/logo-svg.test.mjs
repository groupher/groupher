import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import test from 'node:test'

import { JSDOM } from 'jsdom'

import { inspectLogoSvg } from './logo-svg.mjs'

const wrap = (body) => `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">${body}</svg>`

test('brand SVG reports local definitions for per-instance isolation', () => {
  const data = inspectLogoSvg(
    wrap('<defs><linearGradient id="brand"/></defs><path fill="url(#brand)" d="M0 0"/>'),
    'brand.svg',
  )
  assert.deepEqual(data, { viewBox: '0 0 10 10', needsInstanceIds: true })
})

test('brand admission rejects missing references, active markup and external assets', () => {
  for (const rejected of [
    '<path fill="url(#missing)"/>',
    '<script/>',
    '<style>path { fill: black }</style>',
    '<path onclick="someCall()"/>',
    '<path xml:base="https://example.com/"/>',
    '<path fill="url(\'https://example.com/a b\')"/>',
    '<path fill="url(https://example.com/brand.svg)"/>',
    '<use href="https://example.com/brand.svg"/>',
  ]) {
    assert.throws(() => inspectLogoSvg(wrap(rejected), 'brand.svg'))
  }
})

test('the published logo sprite carries each referenced license notice once', async () => {
  const root = new URL('../logos/', import.meta.url)
  const { entries } = JSON.parse(await readFile(new URL('catalog.json', root), 'utf8'))
  const spriteEntries = entries.filter(({ inline }) => !inline)
  const licenses = [...new Set(spriteEntries.map(({ licenseFile }) => licenseFile).filter(Boolean))]
  const notices = await Promise.all(
    licenses.sort().map((file) => readFile(new URL(file, root), 'utf8')),
  )
  const sprite = await readFile(
    new URL('../generated/svg/logos.sprite.svg', import.meta.url),
    'utf8',
  )
  const { window } = new JSDOM(sprite, { contentType: 'image/svg+xml' })
  try {
    const root = window.document.documentElement
    assert.deepEqual(
      [...root.querySelectorAll('metadata')].map((node) => node.textContent),
      notices,
    )
    assert.deepEqual(
      [...root.querySelectorAll('symbol')].map((symbol) => symbol.id),
      spriteEntries.map(({ name }) => name),
    )
  } finally {
    window.close()
  }
})

test('brand SVG sources use lowercase paths while preserving component names', async () => {
  const root = new URL('../logos/', import.meta.url)
  const { entries } = JSON.parse(await readFile(new URL('catalog.json', root), 'utf8'))
  for (const entry of entries) {
    assert.match(entry.path, /^[a-z]+\/[a-z0-9]+(?:-[a-z0-9]+)*\.svg$/)
    assert.match(entry.name, /^[A-Z][A-Za-z0-9]*$/)
  }
  for (const [name, path] of [
    ['Groupher', 'product/groupher.svg'],
    ['GroupherLite', 'product/groupher-lite.svg'],
  ]) {
    const entry = entries.find((item) => item.name === name)
    assert.equal(entry.path, path)
    assert.equal(entry.inline, true)
  }
})
