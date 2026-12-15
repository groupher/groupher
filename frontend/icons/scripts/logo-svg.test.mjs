import assert from 'node:assert/strict'
import test from 'node:test'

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
