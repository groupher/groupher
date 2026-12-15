import assert from 'node:assert/strict'
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import test from 'node:test'

import { build } from 'vite'

import { inlineSiteGlyphs } from './site-build.ts'

const root = resolve(import.meta.dirname, '../../..')
const app = join(root, 'frontend/icons/app')

test('client consumers include only selected geometry with no icon-only JS chunk', async (t) => {
  await mkdir(join(root, '.playwright'), { recursive: true })
  const directory = await mkdtemp(join(root, '.playwright/icons-client-check-'))
  t.after(() => rm(directory, { recursive: true, force: true }))
  const entry = ['inbox', 'details'].map((route) => join(directory, `${route}.tsx`))
  for (const [index, file] of entry.entries()) {
    await writeFile(
      file,
      `
      import Close from '@groupher/icons/site/Close'
      import ${index ? 'Link' : 'Copy'} from '@groupher/icons/site/${index ? 'Link' : 'Copy'}'
      document.body.dataset.route = '${index}'
      document.body.append(JSON.stringify(<><Close /><${index ? 'Link' : 'Copy'} /></>))
    `,
    )
  }

  const output = await build({
    root: app,
    configFile: false,
    logLevel: 'silent',
    oxc: { jsx: { runtime: 'automatic' } },
    resolve: { dedupe: ['@groupher/icons', 'react'] },
    plugins: [inlineSiteGlyphs({ localFactory: true })],
    build: { write: false, rolldownOptions: { input: entry } },
  })
  const chunks = (Array.isArray(output) ? output : [output])
    .flatMap((result) => result.output)
    .filter((item) => item.type === 'chunk')
  const entries = chunks.filter((chunk) => chunk.isEntry)
  assert.equal(entries.length, 2)
  const expected = new Set()
  for (const name of ['Close', 'Copy', 'Link']) {
    const file = join(root, 'frontend/icons/site/generated/semantics', `${name}.ts`)
    const source = await readFile(file, 'utf8')
    expected.add(/glyph-[a-f\d]{16}/.exec(source)[0])
  }

  const found = new Set()
  for (const chunk of chunks) {
    const active = Object.entries(chunk.modules).filter(([, module]) => module.renderedLength > 0)
    const glyphs = active.map(([id]) => id).filter((id) => id.includes('/site/generated/geometry/'))
    if (glyphs.length) {
      assert.ok(active.some(([id]) => entry.some((file) => id.endsWith(file))))
      for (const glyph of glyphs) found.add(/glyph-[a-f\d]{16}/.exec(glyph)[0])
    }
    assert.ok(
      active.every(([id]) => !id.includes('/site/generated/index.ts') && !id.includes('/app/src/')),
    )
  }
  assert.deepEqual(found, expected)
})
