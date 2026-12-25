import { execFileSync } from 'node:child_process'
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'
import { parseArgs } from 'node:util'

import { browserDefaults, graphqlPolicy, measureBrowserRoute } from './bundle-browser.mjs'
import { attributeSystemRequests, compareRoutes, inspectApproach } from './bundle-compare.mjs'
import {
  bytesByEncoding,
  collectArtifacts,
  compression,
  findHostArtifacts,
  firstViewScriptIdentity,
  getStaticRouteFiles,
  normalizeBuildAssetNames,
  readJson,
  readStartManifest,
  sha256,
  sumSizes,
} from './bundle-evidence.mjs'
import {
  bundleReportInputHash,
  bundleRouteInputHash,
  bundleToolVersion as toolVersion,
  captureToolFingerprint,
  checkBuildSnapshots,
  checkBundleUpstream,
} from './bundle-provenance.mjs'
import { captureSnapshot, isSnapshotSource, reportMetadata, stableHash } from './snapshot.mjs'

const root = path.resolve(import.meta.dirname, '../../..')

async function landingTextFontHashes() {
  const landing = path.join(root, 'frontend/landing')
  const subsets = path.join(landing, 'node_modules/misans/lib/Normal')
  const files = [
    path.join(landing, 'src/fonts/CalSansVF.woff2'),
    path.join(landing, 'src/fonts/GeistMono.woff2'),
    ...(await readdir(subsets))
      .filter((name) => name.startsWith('MiSansVF.') && name.endsWith('.woff2'))
      .map((name) => path.join(subsets, name)),
  ]
  return new Set(await Promise.all(files.map(async (file) => sha256(await readFile(file)))))
}

const options = parseArgs({
  options: {
    capture: { type: 'string' },
    out: { type: 'string' },
    host: { type: 'string', multiple: true },
    artifacts: { type: 'string' },
    graphs: { type: 'string' },
    snapshot: { type: 'string' },
    experiment: { type: 'string' },
    zero: { type: 'string' },
    usage: { type: 'string' },
    coverage: { type: 'string' },
    'provider-baseline': { type: 'string' },
    baseline: { type: 'string' },
    candidate: { type: 'string' },
    strict: { type: 'boolean' },
  },
}).values

const toolFingerprint = await captureToolFingerprint()
const scenarios = await readJson(path.join(import.meta.dirname, 'bundle-routes.json'))
for (const host of options.host ?? []) {
  if (!Object.hasOwn(scenarios, host)) throw new Error(`Unknown host ${host}`)
}
const selectedScenarios = Object.entries(scenarios).filter(
  ([host]) => !options.host || options.host.includes(host),
)

function requireOptions(...keys) {
  for (const key of keys) {
    if (!options[key]) throw new Error(`--${key} is required`)
  }
}

async function writeReport(result) {
  const report = path.resolve(options.out)
  await mkdir(path.dirname(report), { recursive: true })
  await writeFile(report, `${JSON.stringify(result, null, 2)}\n`, { flag: 'wx' })
  console.log(report)
}

if (options.baseline || options.candidate) {
  requireOptions('baseline', 'candidate', 'out')
  const before = await readJson(options.baseline)
  const after = await readJson(options.candidate)
  const routes = compareRoutes(before, after, {
    toolFingerprint,
    requiredRoutes: selectedScenarios.flatMap(([, routes]) => routes),
  })
  await writeReport({ baseline: before.snapshotId, candidate: after.snapshotId, routes })
  if (options.strict && routes.some((route) => route.status !== 'passed')) process.exitCode = 1
} else {
  requireOptions('artifacts', 'graphs', 'out')
  await capture()
}

async function capture() {
  const configured = options.capture ? await readJson(options.capture) : {}
  const usage = options.usage ? await readJson(options.usage) : null
  const coverage = options.coverage ? await readJson(options.coverage) : null
  const source = options.snapshot ? await readJson(options.snapshot) : captureSnapshot(root)
  const snapshot = options.snapshot
    ? { ...source, files: new Map(Object.entries(source.files)), deleted: new Set(source.deleted) }
    : source
  const zeroSource = options.zero
    ? await readJson(path.join(options.zero, 'source-snapshot.json'))
    : null
  checkBuildSnapshots(snapshot, zeroSource)
  const upstream = await checkBundleUpstream(snapshot, { usage, coverage })
  const conditions = {
    node: process.version,
    platform: `${os.platform()}-${os.arch()}`,
    release: os.release(),
    pnpm: execFileSync('pnpm', ['--version'], { encoding: 'utf8', cwd: root }).trim(),
    compression,
    toolVersion,
  }

  const artifactDirectory = path.resolve(options.artifacts)
  const iconInventory = await readJson(
    path.join(artifactDirectory, 'icons-distribution.json'),
  ).catch((error) => {
    if (error.code === 'ENOENT') return null
    throw error
  })
  const iconDirectory = iconInventory
    ? path.join(artifactDirectory, 'icons-distribution')
    : undefined
  const routes = []
  const builds = {}
  const screenshotRoot = path.dirname(path.resolve(options.out))
  await mkdir(screenshotRoot, { recursive: true })
  const { chromium } = await import('@playwright/test')
  const channel = process.env.PLAYWRIGHT_USE_SYSTEM_CHROME === '1' ? 'chrome' : 'chromium'
  const browser = await chromium.launch({ channel })
  try {
    for (const [host, matrix] of selectedScenarios) {
      const roots = await findHostArtifacts(path.resolve(options.artifacts), host)
      const platformAssets =
        host === 'community'
          ? (await findHostArtifacts(path.resolve(options.artifacts), 'landing')).client
          : undefined
      const textFontHashes = host === 'landing' ? await landingTextFontHashes() : undefined
      const clientGraph = await readJson(path.join(options.graphs, host, `${host}-client.json`))
      if (clientGraph.zeroReference)
        throw new Error(`A zero-reference build cannot be measured as ${host} product output`)
      const zeroGraph = options.zero
        ? await readJson(path.join(options.zero, 'build', host, `${host}-client.json`))
        : null
      if (zeroGraph && inspectApproach(zeroGraph).glyphs.length) {
        throw new Error(`Zero-reference branch unexpectedly retains system geometry in ${host}`)
      }
      if (zeroGraph && !zeroGraph.zeroReference)
        throw new Error(`Missing zero-reference branch for ${host}`)
      const serverGraph = roots.server
        ? await readJson(path.join(options.graphs, host, `${host}-ssr.json`))
        : null
      const totals = await collectArtifacts(roots)
      const manifest = roots.server ? await readStartManifest(roots.server) : null
      const originalGraph = options['provider-baseline']
        ? await readJson(path.join(options['provider-baseline'], host, `${host}-client.json`))
        : null
      const moduleInfo = inspectApproach({ ...clientGraph, baselineGraph: originalGraph })
      const expectedShapes = referencedShapes(host, usage, coverage)
      const hashes = {
        clientGraph: stableHash(clientGraph),
        providerBaseline: originalGraph ? stableHash(originalGraph) : null,
        serverGraph: serverGraph ? stableHash(serverGraph.files) : null,
      }
      const assetCache = new Map()
      const builtChunks = new Set(
        clientGraph.files.filter(({ type }) => type === 'chunk').map(({ file }) => file),
      )
      const normalizeAssetNames = normalizeBuildAssetNames(clientGraph.files)
      const getAsset = (file) => {
        if (!assetCache.has(file)) {
          assetCache.set(
            file,
            readFile(path.join(roots.client, file)).then(async (bytes) => ({
              file,
              sha256: sha256(bytes),
              identity: builtChunks.has(file)
                ? JSON.stringify([
                    normalizeAssetNames(file),
                    sha256(normalizeAssetNames(bytes.toString('utf8'))),
                  ])
                : null,
              ...(await bytesByEncoding(bytes)),
            })),
          )
        }
        return assetCache.get(file)
      }
      builds[host] = { hashes, moduleInfo, totals }

      for (const row of matrix) {
        const staticFiles = manifest
          ? getStaticRouteFiles(manifest, clientGraph, row.routeId, host)
          : []
        const collectStatic = async (ext) => {
          const assets = await Promise.all(
            staticFiles.filter((file) => file.endsWith(ext)).map(getAsset),
          )
          return { files: assets, ...sumSizes(assets) }
        }
        const staticGraph = manifest
          ? {
              js: await collectStatic('.js'),
              css: await collectStatic('.css'),
            }
          : null

        const artifact = host === 'landing' || host === 'widget'
        const profiles =
          configured[row.id] ??
          (artifact
            ? [
                {
                  mode: 'artifact',
                  environment: 'archived production assets',
                  fixture: 'public build artifact',
                  role: 'anonymous',
                },
              ]
            : [null])
        for (const profile of profiles) {
          const route = {
            ...row,
            ...(profile?.ready && { ready: profile.ready }),
            ...(profile?.interactions && { interactions: profile.interactions }),
          }
          const id = profile?.name ? `${route.id}-${profile.name}` : route.id
          if (!/^[a-z0-9-]+$/.test(id)) throw new Error(`Invalid route or profile name ${id}`)
          const browserOptions = { ...browserDefaults, ...profile?.browser }
          const captureMode = profile?.mode ?? 'unmeasured'
          if (
            !['artifact', 'production', 'ssr-replay', 'development', 'unmeasured'].includes(
              captureMode,
            )
          ) {
            throw new Error(`Invalid measurement mode ${captureMode}`)
          }
          if (captureMode === 'ssr-replay' && artifact)
            throw new Error(`SSR replay needs a Worker bundle for ${host}`)
          if (captureMode === 'artifact' && !artifact) {
            throw new Error(`SSR host ${host} needs a real browser endpoint`)
          }
          const url = new URL(route.path, profile?.origin ?? 'https://icon-bundle-artifact.invalid')
            .href
          const comparison = {
            ...conditions,
            host,
            route: route.path,
            command: `pnpm run build:prod:${host}`,
            mode: captureMode,
            environment: profile?.environment,
            fixture: profile?.fixture,
            fixtureEndpoint: profile?.bindings?.GRAPHQL_ENDPOINT,
            role: profile?.role,
            ready: route.ready,
            interactions: route.interactions ?? [],
            requiredInteractions: route.requiredInteractions ?? [],
            graphql: graphqlPolicy(route, profile),
            browser: { ...browserOptions, channel, version: browser.version() },
          }
          const metadata = reportMetadata(snapshot, {
            toolVersion,
            inputPaths: isSnapshotSource,
            conditions: comparison,
            experiment: options.experiment,
            upstream,
          })
          const result = {
            id,
            host,
            path: route.path,
            purpose: route.purpose,
            ...metadata,
            staticGraph,
            inputs: {
              iconDistribution: iconInventory ? stableHash(iconInventory) : null,
              zero: zeroGraph ? stableHash(zeroGraph) : null,
              expectedGlyphs: expectedShapes ?? profile?.expectedGlyphs ?? null,
              resourceRoles: profile?.resourceRoles ?? {},
            },
          }
          result.inputHash = bundleRouteInputHash(
            { snapshotId: snapshot.snapshotId, toolFingerprint, upstream, builds },
            result,
          )
          if (profile) {
            const screenshot = path.join(screenshotRoot, `${id}.png`)
            result.browser = await measureBrowserRoute({
              browser,
              url,
              route,
              profile,
              host,
              artifacts: { ...roots, platformAssets, iconDirectory, iconInventory },
              screenshot,
              options: browserOptions,
            })
            result.buildVerified =
              verifyAssetProvenance(result.browser, clientGraph, host) &&
              ['production', 'artifact', 'ssr-replay'].includes(captureMode)
            result.browser.firstViewScriptIdentity = await firstViewScriptIdentity(
              result.browser.trace,
              host,
              (file) => (builtChunks.has(file) ? getAsset(file) : null),
            )
            result.attribution = attributeSystemRequests({
              route: result,
              files: clientGraph.files,
              zeroFiles: zeroGraph?.files,
              resourceRoles: profile.resourceRoles,
              textFontHashes,
              iconInventory,
            })
          }
          const expected = expectedShapes ?? profile?.expectedGlyphs
          result.moduleAudit = {
            ...moduleInfo,
            coverageVerified: Array.isArray(expected),
            unexpectedGlyphs: Array.isArray(expected)
              ? moduleInfo.glyphs.filter((module) => !expected.includes(module))
              : null,
          }
          routes.push(result)
          console.log(`${id}: ${result.browser?.status ?? 'build graph only'}`)
        }
      }
    }
  } finally {
    await browser.close()
  }

  const metadata = reportMetadata(snapshot, {
    toolVersion,
    experiment: options.experiment,
    upstream,
  })
  const report = { ...metadata, toolFingerprint, builds, routes }
  report.inputHash = bundleReportInputHash(report)
  await writeReport(report)
}

function verifyAssetProvenance(browserResult, index, host) {
  const hashes = new Set(
    index.files.filter((file) => file.type === 'chunk').map((file) => file.sha256),
  )
  const origins = new Set([new URL(browserResult.finalUrl).origin, `https://${host}.groupher.com`])
  const scripts = browserResult.trace.filter(
    (request) => request.resource === 'js' && origins.has(new URL(request.url).origin),
  )
  return scripts.length > 0 && scripts.every((request) => hashes.has(request.sha256))
}

function referencedShapes(host, usage, coverage) {
  if (!usage || !coverage) return null
  const provider = coverage.providers[coverage.selected]
  if (!provider || provider.covered !== provider.total)
    throw new Error('Selected Provider coverage is incomplete')
  const used = new Set(
    usage.references
      .filter((row) => row.classification === 'system' && row.consumers?.includes(host))
      .map((row) => row.name),
  )
  if (host === 'widget') {
    return [...used].map((name) => `frontend/icons/generated/svg/site/${name}.svg?raw`)
  }
  return provider.entries
    .filter((icon) => used.has(icon.name) && icon.shape)
    .map((icon) => `frontend/icons/generated/react/site/geometry/${icon.shape}.tsx`)
}
