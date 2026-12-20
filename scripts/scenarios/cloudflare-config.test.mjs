import assert from 'node:assert/strict'
import { mkdtempSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { fileURLToPath, pathToFileURL } from 'node:url'

const root = fileURLToPath(new URL('../../', import.meta.url))
const cf = realpathSync(join(root, 'frontend/apply/node_modules/cf'))
const { loadConfig } = await import(pathToFileURL(Bun.resolveSync('@cloudflare/config', cf)).href)

test('Bun config loader reloads and tracks imported local TS dependencies', async (t) => {
  const directory = realpathSync(mkdtempSync(join(tmpdir(), 'cf-config-bun-')))
  t.after(() => rmSync(directory, { recursive: true, force: true }))
  const config = join(directory, 'cloudflare.config.ts')
  const dependency = join(directory, 'value.ts')
  writeFileSync(config, "import { value } from './value.ts'\nexport default { value }\n")
  writeFileSync(dependency, "export const value = 'first'\n")
  const first = await loadConfig(config)
  assert.equal(first.config.value, 'first')
  assert.deepEqual([...first.dependencies].sort(), [config, dependency].sort())

  writeFileSync(dependency, "export const value = 'second'\n")
  const second = await loadConfig(config)
  assert.equal(second.config.value, 'second')
  assert.deepEqual([...second.dependencies].sort(), [config, dependency].sort())
})
