import assert from 'node:assert/strict'
import { test } from 'node:test'

import { iconResourcePath } from './paths.ts'

test('maps public resources without an extra icons prefix', () => {
  for (const resource of [
    '/manifest.json',
    '/lucide/bookmark.svg',
    '/site/Close.svg',
    '/logos/ai/codex.svg',
    '/devicon/github.svg',
    '/licenses/Site.txt',
    '/providers/fa.png',
    '/logos.sprite.svg',
    `/lucide.sprite.${'a'.repeat(64)}.svg`,
  ]) {
    assert.equal(iconResourcePath('/icons' + resource), resource)
  }
})

test('rejects internal routes, encoded paths and arbitrary targets', () => {
  for (const pathname of [
    '/icons/',
    '/icons/gallery-audit',
    '/icons/https://other.example/site/Close.svg',
    '/icons//other.example/site/Close.svg',
    '/icons/manifest.json?debug=true',
    '/icons/site/%43lose.svg',
    '/icons/site/../admin.svg',
    '/icons/site/Close.svg.js',
    '/icons/lucide.sprite.bad.svg',
    '/icons/icons/lucide/bookmark.svg',
    '/site/Close.svg',
  ]) {
    assert.equal(iconResourcePath(pathname), undefined, pathname)
  }
})
