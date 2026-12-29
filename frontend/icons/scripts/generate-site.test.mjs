import assert from 'node:assert/strict'
import test from 'node:test'

import { buildSite, compileSvg, readInputs } from './generate-site.mjs'

const source = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'

test('SVG parsing preserves geometry and rejects active markup and external references', () => {
  assert.match(
    compileSvg(`${source}<path fill="none" stroke-width="2" d="M0 0" /></svg>`, 'test').source,
    /strokeWidth=\{"2"\}/,
  )
  for (const invalid of [
    '<script>alert(1)</script>',
    '<path onclick="alert(1)" />',
    '<path fill="url(https://example.org/icon)" />',
    '<use href="https://example.org/icon" />',
    '<path style="fill:red" />',
    '<path id="fixed" />',
  ]) {
    assert.throws(() => compileSvg(`${source}${invalid}</svg>`, 'test'), /unsupported|unsafe/)
  }
  assert.throws(() => compileSvg(`<!DOCTYPE svg>${source}</svg>`, 'test'), /directives/)
})

test('paired states read the designated weight and distinct semantics share geometry', async () => {
  const { catalog } = await readInputs()
  const result = await buildSite(catalog, 'phosphor')
  assert.equal(result.missing.length, 0)
  assert.match(result.generated.get('svg/site/Close.svg'), /<svg[^>]+fill="currentColor"[^>]*>/)
  assert.match(result.generated.get('svg/site/Close.svg'), /aria-hidden="true"/)
  assert.equal(
    result.generated.get('svg/site/Create.svg'),
    result.generated.get('svg/site/Plus.svg'),
  )
  assert.equal(
    result.generated.get('react/site/semantics/AddMember.ts'),
    result.generated.get('react/site/semantics/InviteMember.ts'),
  )
  assert.equal(
    result.generated.get('react/site/semantics/Create.ts'),
    result.generated.get('react/site/semantics/Plus.ts'),
  )
  assert.match(
    result.coverage.phosphor.entries.find(({ name }) => name === 'Bookmarked').path,
    /phosphor\/fill\/bookmark-simple-fill\.svg$/,
  )
  assert.notEqual(
    result.generated.get('react/site/semantics/Bookmark.ts'),
    result.generated.get('react/site/semantics/Bookmarked.ts'),
  )
  const alternate = await buildSite(catalog, 'lucide')
  assert.notEqual(
    alternate.generated.get('react/site/semantics/Close.ts'),
    result.generated.get('react/site/semantics/Close.ts'),
  )

  delete catalog.providers.phosphor.Bookmarked
  const incomplete = await buildSite(catalog, 'phosphor')
  assert.deepEqual(
    incomplete.missing.map(({ name }) => name),
    ['Bookmarked'],
  )
  assert.equal(incomplete.generated.has('react/site/index.ts'), false)
})

test('Fill is limited to explicitly paired states and pairs are mutually declared', async () => {
  const { catalog } = await readInputs()
  catalog.providers.phosphor.Close = 'x:fill'
  await assert.rejects(buildSite(catalog, 'phosphor'), /Fill requires/)
  catalog.providers.phosphor.Close = 'x'
  delete catalog.entries.find(({ name }) => name === 'Bookmarked').pair
  await assert.rejects(buildSite(catalog, 'phosphor'), /Invalid state pair/)
})
