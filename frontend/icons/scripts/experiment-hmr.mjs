import assert from 'node:assert/strict'
import { cp, mkdir, readFile, readdir, writeFile } from 'node:fs/promises'
import { createRequire } from 'node:module'
import path from 'node:path'
import { setTimeout } from 'node:timers/promises'
import { pathToFileURL } from 'node:url'
import { parseArgs } from 'node:util'

import { chromium } from '@playwright/test'
import { createServer, DevEnvironment, version } from 'vite'

import { reactIcons } from './react-icons-vite.mjs'

const root = path.resolve(import.meta.dirname, '../../..')
const {
  values: { out },
} = parseArgs({ options: { out: { type: 'string' } } })
if (!out) throw new Error('Specify --out as a new directory under .playwright/')
const evidence = path.resolve(out)
if (!evidence.startsWith(path.join(root, '.playwright') + path.sep)) {
  throw new Error('HMR fixture output must stay under .playwright/')
}
await mkdir(path.dirname(evidence), { recursive: true })
await mkdir(evidence)
const fixture = path.join(evidence, 'source')
const site = path.join(fixture, 'site')
await mkdir(fixture, { recursive: true })
await cp(path.join(root, 'frontend/icons/site'), site, { recursive: true })
const generatedSite = path.join(fixture, 'generated/react/site')
await cp(path.join(root, 'frontend/icons/generated/react/site'), generatedSite, { recursive: true })
const requireWorkspace = createRequire(path.join(root, 'frontend/workspace/package.json'))
const { default: viteReact } = await import(
  pathToFileURL(requireWorkspace.resolve('@vitejs/plugin-react'))
)
const html =
  '<!doctype html><html><body><div id="root"></div><script type="module" src="/main.tsx"></script></body></html>'
await writeFile(path.join(fixture, 'index.html'), html)
await writeFile(
  path.join(fixture, 'main.tsx'),
  `import {createRoot} from 'react-dom/client'
import App from './App'
createRoot(document.querySelector('#root')!).render(<App />)
`,
)
await writeFile(
  path.join(fixture, 'App.tsx'),
  `import {useState} from 'react'
import * as Icon from '@groupher/icons/site'
export default function App(){
 const [count,setCount]=useState(0)
 return <main><button onClick={()=>setCount(count+1)}>Count {count}</button><Icon.Close data-figure="close"/><Icon.Copy data-figure="copy" /></main>
}
`,
)

// Vite transforms modules and computes HMR boundaries without opening a listener.
const payloads = []
const server = await createServer({
  root: fixture,
  configFile: false,
  logLevel: 'silent',
  appType: 'custom',
  cacheDir: path.join(fixture, '.vite-fixture'),
  plugins: [reactIcons(), viteReact()],
  resolve: {
    alias: [
      { find: /^@groupher\/icons\/site\//, replacement: path.join(generatedSite, 'semantics/') },
    ],
  },
  server: { middlewareMode: true, ws: false, hmr: true, watch: null, fs: { allow: [root] } },
  environments: {
    client: {
      dev: {
        createEnvironment(name, config, context) {
          return new DevEnvironment(name, config, {
            ...context,
            hot: true,
            transport: {
              send(payload) {
                payloads.push(payload)
              },
            },
          })
        },
      },
    },
  },
})
assert.equal(server.httpServer, null)
let browser
let context
const observed = []
const errors = []
let navigations = 0
try {
  browser = await chromium.launch({
    channel: process.env.PLAYWRIGHT_USE_SYSTEM_CHROME === '1' ? 'chrome' : 'chromium',
  })
  context = await browser.newContext()
  await context.route('**/*', async (route) => {
    const url = new URL(route.request().url())
    if (url.origin !== 'https://icons-hmr.invalid') return route.abort('blockedbyclient')
    observed.push(url.pathname + url.search)
    if (url.pathname === '/')
      return route.fulfill({
        status: 200,
        body: await server.transformIndexHtml('/', html),
        contentType: 'text/html',
      })
    try {
      const result = await server.environments.client.transformRequest(url.pathname + url.search)
      return route.fulfill(
        result
          ? { status: 200, body: result.code, contentType: 'text/javascript' }
          : { status: 404, body: 'not transformed' },
      )
    } catch (e) {
      errors.push(String(e))
      console.log('transform failed', url.pathname, String(e).slice(0, 350))
      return route.fulfill({ status: 500, body: 'transform failed' })
    }
  })
  const page = await context.newPage()
  page.on('framenavigated', (frame) => {
    if (frame === page.mainFrame()) navigations++
  })
  page.on('pageerror', (e) => errors.push(e.message))
  page.on('console', (m) => {
    if (m.type() === 'error') errors.push(m.text())
  })
  // Carry the actual Vite update messages through an in-process transport in Chrome.
  await page.addInitScript(() => {
    class Transport extends EventTarget {
      OPEN = 1
      readyState = 1
      constructor() {
        super()
        window.__viteFixtureSocket = this
      }
      send() {}
      close() {}
    }
    window.WebSocket = Transport
    window.__viteFixtureDeliver = (payload) =>
      window.__viteFixtureSocket.dispatchEvent(
        new MessageEvent('message', { data: JSON.stringify(payload) }),
      )
  })
  const started = performance.now()
  await page.goto('https://icons-hmr.invalid/')
  await page.getByRole('button', { name: 'Count 0' }).waitFor()
  const coldMs = Math.round(performance.now() - started)
  const initialRequests = [...observed]
  await page.getByRole('button', { name: 'Count 0' }).click()
  await page.waitForFunction(() => !!window.__viteFixtureSocket)

  const semantics = path.join(generatedSite, 'semantics')
  const getSem = (name) => path.join(semantics, name + '.ts')
  const geometry = async (name) => {
    const exported = await readFile(getSem(name), 'utf8')
    return path.join(
      generatedSite,
      'geometry',
      exported.match(/geometry\/(glyph-[a-f0-9]+)['"]/)[1] + '.tsx',
    )
  }
  const used = await geometry('Close')
  const copy = await geometry('Copy')
  const allExports = (await readdir(semantics)).filter((file) => file.endsWith('.ts'))
  const unusedExport = path.basename(
    allExports.find((file) => !['Close.ts', 'Copy.ts'].includes(file)),
    '.ts',
  )
  const unused = await geometry(unusedExport)
  assert(
    unused !== used && unused !== copy,
    'Unused geometry must differ from both fixture imports',
  )
  await writeFile(unused, (await readFile(unused, 'utf8')) + '\n// Unused figure measurement\n')
  let target = payloads.length
  server.watcher.emit('change', unused)
  await setTimeout(500)
  assert.equal(payloads.length, target)
  await page.getByRole('button', { name: 'Count 1' }).waitFor()

  const unusedSemantic = path.join(semantics, 'UnusedProbe.ts')
  await writeFile(unusedSemantic, await readFile(getSem(unusedExport), 'utf8'))
  server.watcher.emit('add', unusedSemantic)
  const index = path.join(generatedSite, 'index.ts')
  await writeFile(
    index,
    (await readFile(index, 'utf8')) +
      "\nexport { default as UnusedProbe } from './semantics/UnusedProbe'\n",
  )
  server.watcher.emit('change', index)
  await setTimeout(500)
  assert.equal(payloads.length, target)

  const initialPath = await page.locator('svg[data-figure="close"] path').first().getAttribute('d')
  assert(initialPath)
  const original = await readFile(used, 'utf8')
  const edited = original.replace(initialPath, 'M10 10L20 20')
  assert.notEqual(edited, original, 'Expected the rendered path in the generated component source')
  await writeFile(used, edited)
  const updateStart = performance.now()
  server.watcher.emit('change', used)
  for (let wait = 0; wait < 50 && payloads.length === target; wait++) await setTimeout(30)
  const geometryPayload = payloads.slice(target)
  assert(geometryPayload.length > 0)
  assert(geometryPayload.every((p) => p.type !== 'full-reload'))
  for (const payload of geometryPayload)
    await page.evaluate((p) => window.__viteFixtureDeliver(p), payload)
  await page
    .locator('svg[data-figure="close"] path[d="M10 10L20 20"]')
    .waitFor({ state: 'attached' })
  await page.getByRole('button', { name: 'Count 1' }).waitFor()
  const updateMs = Math.round(performance.now() - updateStart)

  target = payloads.length
  await writeFile(getSem('Close'), await readFile(getSem('Copy'), 'utf8'))
  server.watcher.emit('change', getSem('Close'))
  for (let wait = 0; wait < 50 && payloads.length === target; wait++) await setTimeout(30)
  const mappingPayload = payloads.slice(target)
  assert(mappingPayload.length > 0)
  assert(mappingPayload.every((p) => p.type !== 'full-reload'))
  for (const payload of mappingPayload)
    await page.evaluate((p) => window.__viteFixtureDeliver(p), payload)
  await page.waitForFunction(() => {
    const close = document.querySelector('svg[data-figure="close"] path')?.getAttribute('d')
    const copy = document.querySelector('svg[data-figure="copy"] path')?.getAttribute('d')
    return close && close === copy
  })
  await page.getByRole('button', { name: 'Count 1' }).waitFor()
  assert.equal(navigations, 1)
  assert.deepEqual(errors, [])
  await writeFile(
    path.join(evidence, 'report.json'),
    JSON.stringify(
      {
        engineVersion: version,
        browserVersion: browser.version(),
        kind: 'isolated Vite middleware plus in-process hot channel and real React Refresh in Chrome',
        coldMs,
        updateMs,
        initialRequests,
        geometryPayload,
        mappingPayload,
        navigations,
        unusedChangesReload: false,
        statePreserved: true,
        errors,
      },
      null,
      2,
    ) + '\n',
  )
  await page.screenshot({ path: path.join(evidence, 'hmr.png') })
  console.log('Transformed namespace Vite HMR state preservation passed')
} catch (e) {
  await writeFile(
    path.join(evidence, 'failure.json'),
    JSON.stringify({ error: String(e), errors, observed, payloads }, null, 2),
  )
  throw e
} finally {
  await context?.close()
  await browser?.close()
  await server.close()
}
