import assert from 'node:assert/strict'
import { test } from 'node:test'

import { createManifest } from './manifest.mjs'

test('only changes the immutable resource address of a changed sprite', () => {
  const first = createManifest({
    lucide: { icons: ['book', 'arrow'], sprite: '<svg id="lucide"/>' },
    fa: { icons: ['star'], sprite: '<svg id="fa"/>' },
  })
  const second = createManifest({
    fa: { icons: ['star'], sprite: '<svg id="fa"/>' },
    lucide: { icons: ['arrow', 'book'], sprite: '<svg id="lucide-2"/>' },
  })
  const a = JSON.parse(first.manifest)
  const b = JSON.parse(second.manifest)
  assert.deepEqual(a.fa, b.fa)
  assert.deepEqual(a.lucide.icons, b.lucide.icons)
  assert.notEqual(a.lucide.sprite, b.lucide.sprite)
  assert.equal(first.immutable.get(a.lucide.sprite), '<svg id="lucide"/>')
  assert.equal(second.immutable.get(b.lucide.sprite), '<svg id="lucide-2"/>')
})

test('rejects duplicate and unsafe names before publication', () => {
  for (const icons of [['book', 'book'], ['../book'], ['book.svg']]) {
    assert.throws(() => createManifest({ lucide: { icons } }), /Invalid or duplicate/)
  }
})
