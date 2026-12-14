import { readFileSync } from 'node:fs'

import { build } from 'esbuild'
import { Miniflare, convertV4MiniflareOptions } from 'miniflare'

const [name, rawRedirect, existingFile, extra] = process.argv.slice(2)
const resource = URL.parse(process.env.MCP_RESOURCE || '')
const redirect = URL.parse(rawRedirect || '')

if (
  !name?.trim() ||
  name.length > 80 ||
  extra ||
  !resource ||
  resource.protocol !== 'https:' ||
  resource.href !== resource.origin + '/mcp' ||
  !redirect ||
  redirect.username ||
  redirect.password ||
  redirect.hash ||
  redirect.search ||
  !(
    redirect.protocol === 'https:' ||
    (redirect.protocol === 'http:' && redirect.hostname === '127.0.0.1' && redirect.port)
  )
) {
  throw new Error(
    'Expected MCP_RESOURCE and arguments: name, HTTPS or loopback callback, existing manifest (optional)',
  )
}

const existing = existingFile ? JSON.parse(readFileSync(existingFile, 'utf8')) : []
const bundle = await build({
  entryPoints: [new URL('./prepare-client-worker.ts', import.meta.url).pathname],
  bundle: true,
  write: false,
  format: 'esm',
  external: ['cloudflare:workers'],
})

const mf = new Miniflare(
  convertV4MiniflareOptions({
    workers: [
      {
        name: 'mcp-client-preparation',
        modules: [{ type: 'ESModule', path: 'worker.mjs', contents: bundle.outputFiles[0].text }],
        compatibilityDate: '2026-11-25',
        kvNamespaces: ['OAUTH_KV'],
      },
    ],
  }),
)
try {
  const kv = await mf.getKVNamespace('OAUTH_KV')
  for (const { key, value } of existing) await kv.put(key, value)
  const response = await mf.dispatchFetch(resource.href, {
    method: 'POST',
    body: JSON.stringify({ name, redirect: redirect.href }),
  })
  if (!response.ok) throw new Error(await response.text())

  const manifest = []
  let cursor
  do {
    const page = await kv.list({ cursor })
    for (const { name: key } of page.keys) manifest.push({ key, value: await kv.get(key) })
    cursor = page.list_complete ? undefined : page.cursor
  } while (cursor)
  process.stdout.write(JSON.stringify(manifest, null, 2) + '\n')
} finally {
  await mf.dispose()
}
