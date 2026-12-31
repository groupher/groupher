import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'

import { validatePublicCacheTemplate } from './check-public-cache-template.mjs'

const contract = JSON.parse(readFileSync(new URL('../public-cache.json', import.meta.url)))
const fixture = JSON.parse(
  readFileSync(new URL('../fixtures/public-cache-tags-v1.json', import.meta.url)),
)

test('accepts every shared template and sample', () => {
  assert.doesNotThrow(() => validatePublicCacheTemplate(contract, fixture))
})

for (const [name, mutate, message] of [
  [
    'new template without a sample',
    (c) => {
      c.tagTemplates.extra = 'extra[{community}]'
    },
    /extra has no sample/,
  ],
  [
    'unknown sample type',
    (_c, f) => {
      f.vectors[0].type = 'unknown'
    },
    /unknown type unknown/,
  ],
  [
    'version mismatch',
    (_c, f) => {
      f.version += 1
    },
    /version mismatch/,
  ],
  [
    'missing placeholder parameter',
    (_c, f) => {
      delete f.vectors[0].input.community
    },
    /missing placeholder parameter community/,
  ],
  [
    'wrong expected value',
    (_c, f) => {
      f.vectors[0].expected = 'wrong'
    },
    /template renders/,
  ],
]) {
  test(`rejects ${name}`, () => {
    const c = structuredClone(contract)
    const f = structuredClone(fixture)
    mutate(c, f)
    assert.throws(() => validatePublicCacheTemplate(c, f), message)
  })
}
