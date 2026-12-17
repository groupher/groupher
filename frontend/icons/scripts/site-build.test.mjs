import assert from 'node:assert/strict'
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import path from 'node:path'
import test from 'node:test'

import { build } from 'vite'

import { inlineSiteGlyphs } from './site-build.ts'

const semantics = path.resolve(import.meta.dirname, '../generated/react/site/semantics')
const sourceGeometry = path.resolve(semantics, '../geometry')

test('client builds reuse the same glyph within a chunk and keep dynamic chunks self-contained', async (t) => {
  const fixture = await mkdtemp(path.join(tmpdir(), 'groupher-site-build-'))
  t.after(() => rm(fixture, { recursive: true, force: true }))

  const semantic = await readFile(path.join(semantics, 'Close.ts'), 'utf8')
  const key = /geometry\/(glyph-[a-f0-9]{16})/.exec(semantic)?.[1]
  assert.ok(key, 'The experiment uses the committed Close mapping')
  const geometry = await readFile(path.join(sourceGeometry, key + '.tsx'), 'utf8')
  const outline = /['"](M[^'"]+)['"]/.exec(geometry)?.[1]
  assert.ok(outline, 'The experiment uses the selected provider’s path')

  await Promise.all(
    Object.entries({
      'index.html': '<!doctype html><main></main><script type="module" src="/main.ts"></script>',
      'main.ts': `import A from './left'
import B from './right'
const host = document.querySelector('main')!
host.textContent = 'É 中 ' + (A === B)
host.onclick = () => import('./other-route').then(route => route.default())
`,
      'left.ts': "export { default } from '@groupher/icons/site/Close'",
      'right.ts': "import Close from '@groupher/icons/site/Close'; export default Close",
      'other-route.ts':
        "import Close from '@groupher/icons/site/Close'; export default () => Close",
    }).map(([file, content]) => writeFile(path.join(fixture, file), content)),
  )

  for (const localFactory of [false, true]) {
    await t.test(`localFactory=${localFactory}`, async () => {
      const result = await build({
        root: fixture,
        configFile: false,
        logLevel: 'silent',
        plugins: [
          inlineSiteGlyphs({ localFactory, publishLicense: localFactory }),
          {
            name: 'resolve-fixture-icons',
            resolveId: (id) =>
              id === '@groupher/icons/site/Close' ? path.join(semantics, 'Close.ts') : undefined,
          },
        ],
        build: {
          write: false,
          sourcemap: true,
          rollupOptions: {
            output: { banner: 'globalThis.__glyphFixtureBanner = "É 中";' },
          },
        },
      })
      const files = (Array.isArray(result) ? result : [result]).flatMap((item) => item.output)
      const license = files.find((file) => file.fileName === 'icons/licenses/Site.txt')
      if (localFactory) {
        assert.equal(license?.type, 'asset')
        assert.deepEqual(
          Buffer.from(license.source),
          await readFile(new URL('../generated/react/site/LICENSE.txt', import.meta.url)),
        )
      } else {
        assert.equal(license, undefined)
      }
      const chunks = files.filter((file) => file.type === 'chunk')
      const entry = chunks.find((chunk) => chunk.isEntry)
      const dynamic = chunks.find((chunk) => chunk.isDynamicEntry)
      assert.ok(entry)
      assert.ok(dynamic)

      // The authored route remains asynchronous and neither route pulls a new glyph-only chunk.
      assert.deepEqual(entry.dynamicImports, [dynamic.fileName])
      assert.deepEqual(
        chunks
          .filter((chunk) => chunk.code.includes(outline))
          .map((chunk) => chunk.fileName)
          .sort(),
        [entry.fileName, dynamic.fileName].sort(),
      )
      for (const chunk of [entry, dynamic]) {
        assert.equal(chunk.code.split(outline).length - 1, 1)
        assert.ok(!chunk.code.includes('__groupher_chunk_glyph__:'))
        assert.ok(chunk.map?.sources.some((file) => file.includes(key + '.tsx')))
        assert.match(chunk.code, /__glyphFixtureBanner=[`'"]É 中[`'"]/)
      }
    })
  }
})
