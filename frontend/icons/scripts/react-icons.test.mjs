import assert from 'node:assert/strict'
import { test } from 'node:test'

import { transformReactIcons } from './react-icons.mjs'

test('lowers only bound icon members and preserves JSX, type queries and sourcemaps', () => {
  const input = `'use client'
import * as Icon from '@groupher/icons/site'
import * as Logo from '@groupher/icons/logos'
type CloseComponent = typeof Icon.Close
const deferred = (Icon) => <Icon.Dynamic />
const GroupherIconClose = 1
const View = () => <Icon.Close><Logo.Codex /></Icon.Close>
const choices = [{ Glyph: Icon.Close }, { Glyph: Icon.Copy }]
`
  const { code, map } = transformReactIcons(input, 'screen.tsx')
  assert.match(code, /^'use client'/)
  assert.match(code, /import GroupherIconClose2 from "@groupher\/icons\/site\/Close"/)
  assert.match(code, /import GroupherIconCopy from "@groupher\/icons\/site\/Copy"/)
  assert.match(code, /type CloseComponent = typeof GroupherIconClose2/)
  assert.match(code, /<Icon.Dynamic \/>/)
  assert.match(code, /<GroupherIconClose2><GroupherLogoCodex \/><\/GroupherIconClose2>/)
  assert.equal(code.match(/\/site\/Close/g).length, 1)
  assert.deepEqual(map.sourcesContent, [input])
  assert.ok(map.mappings.length)
})

test('rejects non-canonical React imports and namespace escape paths', () => {
  for (const code of [
    "import * as Icons from '@groupher/icons/site'",
    "import { Close } from '@groupher/icons/site'",
    "import Close from '@groupher/icons/site/Close'",
  ])
    assert.throws(() => transformReactIcons(code, 'screen.tsx'), /react-icon-/)

  for (const expression of [
    "Icon['Close']",
    'Icon[name]',
    'Icon',
    'Icon?.Close',
    'Object.keys(Icon)',
    '({...Icon})',
  ]) {
    assert.throws(
      () =>
        transformReactIcons(
          `import * as Icon from '@groupher/icons/site'; ${expression}`,
          'screen.tsx',
        ),
      /namespace-/,
    )
  }
})

test('rejects dynamic and type imports as well as re-exported aggregates', () => {
  for (const code of [
    "export type * from '@groupher/icons/site'",
    "export * as Glyphs from '@groupher/icons/site'",
    "const glyphs = import('@groupher/icons/site')",
    "type Close = typeof import('@groupher/icons/site').Close",
  ]) {
    assert.throws(() => transformReactIcons(code, 'screen.ts'), /icon-entry-indirection/)
  }
})

test('removes system components and native SVG only from zero-reference builds', () => {
  const { code } = transformReactIcons(
    `import * as Icon from '@groupher/icons/site'
import * as Logo from '@groupher/icons/logos'
import raw from '@groupher/icons/svg/site/Close.svg?raw'
const View = () => <>{raw}<Icon.Close /><Logo.Codex /></>
`,
    'screen.tsx',
    { emptySystemIcons: true },
  )
  assert.match(code, /function GroupherIconClose\(\) \{ return null \}/)
  assert.match(code, /import GroupherLogoCodex from "@groupher\/icons\/logos\/Codex"/)
  assert.match(code, /const raw = '';/)
  assert.match(code, /<GroupherIconClose \/><GroupherLogoCodex \/>/)
})
