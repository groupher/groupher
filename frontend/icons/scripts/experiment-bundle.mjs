import { mkdir, readFile, readdir, writeFile } from 'node:fs/promises'
import path from 'node:path'
import { parseArgs } from 'node:util'

import { build, createServer, version as viteVersion } from 'vite'

import { bytesByEncoding, sumSizes } from './bundle-evidence.mjs'
import { buildSite, packageRoot, readInputs } from './generate-site.mjs'
import { captureSnapshot, reportMetadata } from './snapshot.mjs'

const root = path.resolve(packageRoot, '../..')
const options = parseArgs({
  options: { out: { type: 'string' }, legacy: { type: 'string' } },
}).values
if (!options.out || !options.legacy)
  throw new Error('Specify --out and archived --legacy source directory')

const output = path.resolve(options.out)
const fixture = path.dirname(output)
if (!fixture.startsWith(path.join(root, '.playwright') + path.sep)) {
  throw new Error('Place the experiment under .playwright/')
}

const fixedIcons = ['Close', 'Copy', 'Plus']
const cases = [
  { mode: 'legacy', size: 20, configuration: 'fixed' },
  ...['subpath', 'named', 'namespace'].flatMap((mode) =>
    [20, 200, 1000].map((size) => ({ mode, size, configuration: 'fixed' })),
  ),
  ...['zero', 'one', 'conditional', 'table', 'same-source', 'routes'].map((configuration) => ({
    mode: 'namespace',
    size: 20,
    configuration,
  })),
  { mode: 'namespace', size: 20, configuration: 'fixed', provider: 'lucide' },
]

const { catalog } = await readInputs()
const phosphorRegular = path.join(root, 'node_modules/@phosphor-icons/core/assets/regular')
const sources = (await readdir(phosphorRegular))
  .filter((file) => file.endsWith('.svg'))
  .map((file) => file.slice(0, -4))
  .filter((file) => !Object.values(catalog.providers.phosphor).includes(file))
  .sort()

function fixtureCatalog(size, selected) {
  const names =
    selected === 'lucide'
      ? fixedIcons
      : [...fixedIcons, 'Bookmark', 'Bookmarked', 'AddMember', 'InviteMember', 'Link']
  const entries = catalog.entries.filter((entry) => names.includes(entry.name))
  const selectedMappings = {
    ...Object.fromEntries(
      Object.entries(catalog.providers[selected]).filter(([name]) => names.includes(name)),
    ),
  }
  const total = selected === 'lucide' ? entries.length : size
  for (let count = 0; entries.length < total; count += 1) {
    const name = `Fixture${String(count + 1).padStart(4, '0')}`
    entries.push({
      name,
      category: catalog.categories[0],
      description: name,
      keywords: ['experiment'],
    })
    selectedMappings[name] = sources[count]
  }
  return { ...catalog, entries, providers: { [selected]: selectedMappings } }
}

async function stageGenerated(size, provider) {
  const stage = path.join(fixture, `catalog-${provider}-${size}`, 'site')
  await mkdir(stage, { recursive: true })
  const experimentCatalog = fixtureCatalog(size, provider)
  const { generated, coverage, missing } = await buildSite(experimentCatalog, provider)
  if (missing.length) throw new Error(`Experiment Provider missing ${JSON.stringify(missing)}`)
  for (const [file, source] of generated) {
    const target = path.join(stage, 'generated', file)
    await mkdir(path.dirname(target), { recursive: true })
    await writeFile(target, source)
  }
  await writeFile(
    path.join(stage, 'glyph.tsx'),
    await readFile(path.join(packageRoot, 'site/glyph.tsx')),
  )
  return { stage, geometry: coverage[provider].geometryCount }
}

const datasets = new Map()
const results = []
for (const scenario of cases) {
  const provider = scenario.provider ?? 'phosphor'
  const key = `${provider}-${scenario.size}`
  if (!datasets.has(key)) datasets.set(key, await stageGenerated(scenario.size, provider))
  const dataset = datasets.get(key)
  const result = await run(scenario, dataset)
  results.push(result)
  console.log(
    `${scenario.mode}/${key}/${scenario.configuration}: ${result.production.shapes.length} retained SVG implementations`,
  )
}

const metadata = reportMetadata(captureSnapshot(root), {
  toolVersion: 'icons-experiment/1',
  conditions: {
    platform: process.platform,
    arch: process.arch,
    node: process.version,
    vite: viteVersion,
  },
  extraInputs: { cases, results, catalog },
  experiment: 'static import shape, generated library size, referenced semantics, provider',
})
await writeFile(output, `${JSON.stringify({ ...metadata, results }, null, 2)}\n`, { flag: 'wx' })

function inputFor(configuration) {
  if (configuration === 'zero') return [[], 'null']
  if (configuration === 'one') return [['Close'], '<Close />']
  if (configuration === 'fixed') return [fixedIcons, '<><Close /><Copy /><Plus /><Codex /></>']
  if (configuration === 'conditional') {
    return [
      ['Close', 'Copy'],
      '{(() => { const Glyph = active ? Close : Copy; return <Glyph /> })()}',
    ]
  }
  if (configuration === 'table') {
    return [
      ['Close', 'Copy', 'Plus', 'Bookmark'],
      '{[{ Glyph: Close }, { Glyph: Copy }, { Glyph: Plus }, { Glyph: Bookmark }].map(({ Glyph }, index) => <Glyph key={index} />)}',
    ]
  }
  if (configuration === 'same-source') {
    return [['AddMember', 'InviteMember'], '<><AddMember /><InviteMember /></>']
  }
  throw new Error(`Unknown fixture mode ${configuration}`)
}

function imports(names, mode) {
  if (!names.length) return ''
  if (mode === 'legacy') {
    return names
      .map((name) => {
        const source = name === 'Close' ? 'CloseLight' : name
        return `import ${name} from ${JSON.stringify(path.resolve(options.legacy, `${source}.tsx`))}`
      })
      .join('\n')
  }
  if (mode === 'subpath') {
    return names.map((name) => `import ${name} from '@groupher/icons/site/${name}'`).join('\n')
  }
  if (mode === 'named') return `import { ${names.join(', ')} } from '@groupher/icons/site'`
  return `import * as Icon from '@groupher/icons/site'\n${names.map((name) => `const ${name} = Icon.${name}`).join('\n')}`
}

async function run(scenario, dataset) {
  const provider = scenario.provider ?? 'phosphor'
  const stage = path.join(
    fixture,
    `case-${scenario.mode}-${provider}-${scenario.size}-${scenario.configuration}`,
  )
  await mkdir(stage, { recursive: true })
  const useRoutes = scenario.configuration === 'routes'
  const writeFixture = (file, content) => writeFile(path.join(stage, file), content)
  if (useRoutes) {
    await writeFixture(
      'left.tsx',
      `${imports(['Close', 'Copy', 'Plus'], scenario.mode)}
export default function Left() { return <><Close /><Copy /><Plus /></> }\n`,
    )
    await writeFixture(
      'right.tsx',
      `${imports(['Close', 'Bookmark', 'Link'], scenario.mode)}
export default function Right() { return <><Close /><Bookmark /><Link /></> }\n`,
    )
    await writeFixture(
      'entry.tsx',
      `import { createRoot } from 'react-dom/client'
const root = createRoot(document.querySelector('#test')!)
const element = (View) => <View />
;(location.hash ? import('./left') : import('./right')).then(({ default: View }) => root.render(element(View)))\n`,
    )
  } else {
    const [names, content] = inputFor(scenario.configuration)
    const logo = content.includes('<Codex')
      ? `import Codex from ${JSON.stringify(path.resolve(options.legacy, 'Codex.tsx'))}`
      : ''
    await writeFixture(
      'entry.tsx',
      `import { createRoot } from 'react-dom/client'
${imports(names, scenario.mode)}\n${logo}
const active = location.hash === '#yes'
createRoot(document.querySelector('#test')!).render(<main>${content === 'null' ? '' : content}</main>)\n`,
    )
  }
  await writeFixture(
    'index.html',
    '<!doctype html><html><body><div id="test"></div><script type="module" src="/entry.tsx"></script></body></html>',
  )
  const config = {
    root: stage,
    configFile: false,
    logLevel: 'silent',
    resolve: {
      alias: [
        {
          find: /^@groupher\/icons\/site$/,
          replacement: path.join(dataset.stage, 'generated/index.ts'),
        },
        {
          find: /^@groupher\/icons\/site\//,
          replacement: path.join(dataset.stage, 'generated/semantics/'),
        },
      ],
    },
    oxc: { jsx: { runtime: 'automatic' } },
  }

  const started = performance.now()
  const output = await build({ ...config, build: { write: false, reportCompressedSize: false } })
  const buildMs = Math.round(performance.now() - started)
  const chunks = (Array.isArray(output) ? output : [output])
    .flatMap((item) => item.output)
    .filter((chunk) => chunk.type === 'chunk')
  const shapeHits = new Map()
  const entries = []
  for (const chunk of chunks) {
    const modules = Object.entries(chunk.modules).filter(([, info]) => info.renderedLength > 0)
    const icons = modules
      .map(([filename]) => filename)
      .filter((filename) => filename.includes('/generated/geometry/'))
    for (const file of icons) {
      const shape = path.basename(file)
      shapeHits.set(shape, (shapeHits.get(shape) ?? 0) + 1)
    }
    entries.push({
      file: chunk.fileName,
      entry: chunk.isEntry,
      imports: chunk.imports,
      dynamicImports: chunk.dynamicImports,
      shapes: icons.map((file) => path.basename(file)),
      forbiddenModules: modules
        .map(([filename]) => filename)
        .filter((filename) =>
          /\/frontend\/icons\/app\/|\/node_modules\/(?:@phosphor-icons|lucide-static)\//.test(
            filename,
          ),
        ),
      ...(await bytesByEncoding(Buffer.from(chunk.code))),
    })
  }
  const native =
    useRoutes || scenario.mode === 'legacy' ? null : await measureNativeModules(config, dataset)
  return {
    ...scenario,
    provider,
    generatedShapes: dataset.geometry,
    production: { chunks: entries, shapes: [...shapeHits], ...sumSizes(entries), buildMs },
    nativeDevelopmentPrototype: native,
  }
}

async function measureNativeModules(config, dataset) {
  // Middleware mode transforms files without starting an application listener.
  // This probe measures the static ESM graph, independent of browser module-preload or HMR.
  const server = await createServer({
    ...config,
    appType: 'custom',
    optimizeDeps: { noDiscovery: true, include: [] },
    server: { middlewareMode: true, hmr: false, watch: null, ws: false },
  })
  try {
    const graph = server.environments.client.moduleGraph
    const visited = new Set()
    const outstanding = ['/entry.tsx']
    const started = performance.now()
    for (const url of outstanding) {
      if (visited.has(url)) continue
      visited.add(url)
      await server.transformRequest(url)
      const module = await graph.getModuleByUrl(url)
      for (const dependency of module?.importedModules ?? []) {
        if (dependency.id?.startsWith(dataset.stage)) outstanding.push(dependency.url)
      }
    }
    return {
      sourceModules: [...visited].filter((url) => url.includes('/generated/')).length,
      transformed: visited.size,
      elapsedMs: Math.round(performance.now() - started),
    }
  } finally {
    await server.close()
  }
}
