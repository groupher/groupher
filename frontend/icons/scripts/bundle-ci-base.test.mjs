import assert from 'node:assert/strict'
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { test } from 'node:test'

import { prepareBaselineRuntime, withBundleObserver } from './bundle-ci-base.mjs'

test('adds only the observation import and plugin to a pre-observer build', () => {
  const source = 'export default defineConfig({\n  plugins: [production()],\n})\n'
  const observed = withBundleObserver(source, 'landing')
  assert.match(
    observed,
    /import \{ observeIconBundle \} from '\.\.\/icons\/scripts\/bundle-build-plugin\.ts'/,
  )
  assert.match(observed, /plugins: \[\s+observeIconBundle\('landing'\),\s+production\(\)\],/)
  assert.equal(withBundleObserver(observed, 'landing'), observed)
})

test('refuses to apply instrumentation twice or to a different plugin shape', () => {
  assert.throws(() => withBundleObserver('  plugins: []\n  plugins: []', 'widget'))
  assert.throws(() => withBundleObserver("import { observeIconBundle } from './unknown'", 'widget'))
})

test('prepares the historical Cloudflare loader and dispatcher for Bun', async () => {
  const directory = await mkdtemp(path.join(tmpdir(), 'icons-baseline-runtime-'))
  try {
    const store = path.join(directory, 'node_modules/.pnpm')
    const config = path.join(
      store,
      '@cloudflare+config@1.0.0-rc.4/node_modules/@cloudflare/config/dist/index.mjs',
    )
    const miniflare = path.join(
      store,
      'miniflare@5.20261123.0-beta/node_modules/miniflare/dist/src/index.js',
    )
    for (const file of [config, miniflare]) await mkdir(path.dirname(file), { recursive: true })
    await writeFile(config, 'async function loadConfig(configPath) { registerConfigHooks(); }')
    await writeFile(miniflare, 'const undici = require("undici");')
    await prepareBaselineRuntime(directory)
    const patched = await readFile(config, 'utf8')
    assert.match(patched, /async function loadConfigWithBun/)
    assert.match(patched, /if \(process.versions.bun\) return loadConfigWithBun/)
    assert.equal(await readFile(miniflare, 'utf8'), 'const undici = require("undici/index.js");')
    await prepareBaselineRuntime(directory)
    assert.equal(await readFile(config, 'utf8'), patched)
  } finally {
    await rm(directory, { recursive: true, force: true })
  }
})
