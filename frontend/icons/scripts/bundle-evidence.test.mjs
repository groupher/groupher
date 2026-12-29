import assert from 'node:assert/strict'
import test from 'node:test'

import { attributeSystemRequests, compareRoutes, inspectApproach } from './bundle-compare.mjs'
import {
  bytesByEncoding,
  firstViewScriptIdentity,
  getAssetFile,
  getStaticRouteFiles,
  normalizeBuildAssetNames,
  sumSizes,
} from './bundle-evidence.mjs'
import {
  bundleReportInputHash,
  bundleRouteInputHash,
  bundleToolVersion,
  checkBuildSnapshots,
  checkBundleUpstream,
  validateBundleReport,
} from './bundle-provenance.mjs'
import { coverageMetadata } from './generate-site.mjs'
import { usageReportMetadata } from './scan-usage.mjs'
import { sourceSnapshotId, stableHash } from './snapshot.mjs'

test('root preloads survive omitted intermediate routes; sibling chunks stay out', () => {
  const manifest = {
    __root__: { css: ['/landing/assets/base.css'], preloads: ['/landing/assets/base.js'] },
    '/$community/doc/': { preloads: ['/landing/assets/doc.js'] },
    '/$community/doc/$id': { preloads: ['/landing/assets/item.js'] },
    '/$community/post/': { preloads: ['/landing/assets/post.js'] },
  }
  const client = {
    files: [
      { file: 'assets/base.js', imports: ['assets/shared.js'] },
      { file: 'assets/shared.js', imports: ['assets/base.js'] },
    ],
  }
  assert.deepEqual(getStaticRouteFiles(manifest, client, '/$community/doc/', 'landing'), [
    'assets/base.css',
    'assets/base.js',
    'assets/doc.js',
    'assets/shared.js',
  ])
  assert.equal(getAssetFile('/landing/intro/home.webp', 'landing'), 'landing/intro/home.webp')
  assert.throws(() => getStaticRouteFiles(manifest, client, '/absent', 'landing'), /absent/)
})

test('compressed sizes are reproducible and aggregate without combining resource contents', async () => {
  const a = Buffer.from('svg '.repeat(20))
  const b = Buffer.from('icon '.repeat(10))
  const first = await bytesByEncoding(a)
  const second = await bytesByEncoding(b)
  assert.deepEqual(await bytesByEncoding(a), first)
  assert.deepEqual(sumSizes([first, second]), {
    bytes: a.length + b.length,
    gzipBytes: first.gzipBytes + second.gzipBytes,
    brotliBytes: first.brotliBytes + second.brotliBytes,
  })
})

function module(id) {
  return { id, bytes: 17 }
}

function chunk(sha256, modules) {
  return { type: 'chunk', sha256, facade: null, exports: [], modules }
}

const glyph = module('frontend/icons/generated/react/site/geometry/glyph-a.tsx')
const business = module('frontend/workspace/src/routes/home.tsx')
const trace = [
  {
    url: 'https://assets.invalid/assets/shared.js',
    phase: 'first',
    resource: 'js',
    sha256: 'shared',
  },
  {
    url: 'https://assets.invalid/assets/icon.js',
    phase: 'interaction',
    resource: 'js',
    sha256: 'isolated',
  },
  { url: 'https://assets.invalid/icons/lucide/file-text.svg', phase: 'first', resource: 'svg' },
]
const files = [chunk('shared', [business, glyph]), chunk('isolated', [glyph])]
const resourceRoles = {
  [trace[2].url]: { role: 'user-selected', evidence: 'Marker fixture selects Lucide file-text' },
}

test('only a proven independent icon chunk counts as a system request', () => {
  const result = attributeSystemRequests({
    route: { browser: { trace } },
    files,
    zeroFiles: [chunk('baseline-shared', [business])],
    resourceRoles,
  })
  assert.equal(result.status, 'measured')
  assert.equal(result.independentRequests, 1)
  assert.deepEqual(
    result.requests.map((request) => request.role),
    ['shared', 'system', 'user-selected'],
  )
})

test('unmatched chunks and unspecified resource roles require attribution', () => {
  const result = attributeSystemRequests({ route: { browser: { trace } }, files })
  assert.equal(result.status, 'unresolved')
  assert.equal(result.zeroBuild, false)
  assert.equal(
    result.requests.every((request) => request.role === 'unresolved'),
    true,
  )
})

test('Widget graph rejects React and Gallery and audits rendered geometry only', () => {
  const react = module('node_modules/.pnpm/react@19/node_modules/react/jsx-runtime.js')
  const other = module('frontend/icons/app/src/App.tsx')
  const wrapper = module('frontend/icons/site/glyph.tsx')
  assert.deepEqual(
    inspectApproach({ host: 'widget', files: [chunk('bundle', [react, other, wrapper, glyph])] }),
    {
      forbidden: [other.id, react.id],
      glyphs: [glyph.id],
    },
  )
})

function route(id, gzipBytes, brotliBytes, conditions = { compression: 1 }) {
  return {
    id,
    host: 'workspace',
    path: '/' + id,
    inputs: { zero: stableHash('zero-build'), expectedGlyphs: [] },
    conditions: { ...conditions, host: 'workspace', route: '/' + id },
    browser: {
      status: 'measured',
      first: {
        resources: {
          js: {
            bytes: { gzipBytes, brotliBytes, bytes: 1200 },
          },
        },
      },
    },
    buildVerified: true,
    attribution: { zeroBuild: true, status: 'measured', independentRequests: 0 },
    moduleAudit: { coverageVerified: true, forbidden: [], unexpectedGlyphs: [] },
  }
}

const toolFingerprint = stableHash('measurement tool')
const report = (routes, revision) => {
  const snapshotId = stableHash(revision)
  const upstream = ['usage', 'coverage'].map((reportType) => ({
    reportType,
    snapshotId,
    inputHash: stableHash([reportType, revision]),
  }))
  const result = {
    schemaVersion: 1,
    toolVersion: bundleToolVersion,
    toolFingerprint,
    commit: revision,
    snapshotId,
    upstream,
    builds: Object.fromEntries(
      routes.map(({ host }) => [
        host,
        { hashes: { clientGraph: stableHash(revision + '-build') } },
      ]),
    ),
    routes: routes.map((row) => ({
      ...row,
      commit: revision,
      snapshotId,
      toolVersion: bundleToolVersion,
      upstream,
      comparisonHash: stableHash(row.conditions),
    })),
  }
  for (const row of result.routes) row.inputHash = bundleRouteInputHash(result, row)
  result.inputHash = bundleReportInputHash(result)
  return result
}
const compare = (before, after, requiredRoutes = []) =>
  compareRoutes(report(before, 'before'), report(after, 'after'), {
    toolFingerprint,
    requiredRoutes,
  })

test('gzip and Brotli are enforced independently on each route', () => {
  const before = [route('a', 300, 200), route('b', 300, 200)]
  const after = [route('a', 100, 2249), route('b', 100, 100)]
  const result = compare(before, after)
  assert.deepEqual(
    result.map(({ status }) => status),
    ['failed', 'passed'],
  )
  assert.match(result[0].reasons.join(), /Brotli/)
})

test('first-view compressed growth up to 2 KiB passes and larger growth fails', () => {
  const before = [route('within', 3000, 3000), route('over', 3000, 3000)]
  const after = [route('within', 5048, 5048), route('over', 5049, 5049)]
  const result = compare(before, after)
  assert.deepEqual(Object.fromEntries(result.map(({ id, status }) => [id, status])), {
    within: 'passed',
    over: 'failed',
  })
  const over = result.find(({ id }) => id === 'over')
  assert.match(over.reasons.join(), /gzip JavaScript grew/)
  assert.match(over.reasons.join(), /Brotli JavaScript grew/)
})

test('only unambiguous emitted asset filenames are normalized', () => {
  const baseline = normalizeBuildAssetNames([{ file: 'assets/vendor-1abCD_ef.js' }])
  const candidate = normalizeBuildAssetNames([{ file: 'assets/vendor-2abCD_ef.js' }])
  assert.equal(
    baseline('import "./vendor-1abCD_ef.js";'),
    candidate('import "./vendor-2abCD_ef.js";'),
  )
  assert.notEqual(
    baseline('import "./vendor-1abCD_ef.js";foo(1);'),
    candidate('import "./vendor-2abCD_ef.js";foo(2);'),
  )
  const distinct = normalizeBuildAssetNames([
    { file: 'assets/vendor-1abCD_ef.js' },
    { file: 'assets/vendor-2abCD_ef.js' },
  ])
  assert.equal(distinct('import "./vendor-1abCD_ef.js";'), 'import "./vendor-1abCD_ef.js";')
  assert.equal(baseline('import "./other-1abCD_ef.js";'), 'import "./other-1abCD_ef.js";')
})

test('chunks sharing a filename stem retain their distinct Vite entry identities', () => {
  const baseline = normalizeBuildAssetNames([
    { file: 'assets/dashboard-En123456.js', facade: 'en/dashboard.ts' },
    { file: 'assets/dashboard-Zh123456.js', facade: 'zh/dashboard.ts' },
  ])
  const candidate = normalizeBuildAssetNames([
    { file: 'assets/dashboard-Zh234567.js', facade: 'zh/dashboard.ts' },
    { file: 'assets/dashboard-En234567.js', facade: 'en/dashboard.ts' },
  ])
  assert.equal(
    baseline('import(`./dashboard-En123456.js`)'),
    candidate('import(`./dashboard-En234567.js`)'),
  )
  assert.notEqual(
    baseline('import(`./dashboard-En123456.js`)'),
    candidate('import(`./dashboard-Zh234567.js`)'),
  )
})

test('first-view identity requires the exact emitted script for every captured response', async () => {
  const entry = {
    url: 'https://example.com/landing/assets/vendor-1abCD_ef.js',
    phase: 'first',
    resource: 'js',
    status: 200,
    sha256: 'served-hash',
  }
  const asset = (file) =>
    file === 'assets/vendor-1abCD_ef.js'
      ? { sha256: 'served-hash', identity: 'script-identity' }
      : null
  const identity = await firstViewScriptIdentity([entry], 'landing', asset)
  assert.match(identity, /^[a-f0-9]{64}$/)
  assert.equal(await firstViewScriptIdentity([entry, entry], 'landing', asset), identity)
  assert.equal(
    await firstViewScriptIdentity(
      [entry, { ...entry, url: 'https://other.com/other.js' }],
      'landing',
      asset,
    ),
    null,
  )
  assert.equal(
    await firstViewScriptIdentity([{ ...entry, sha256: 'different' }], 'landing', asset),
    null,
  )
})

test('compressed growth is only waived for equal raw sizes and matching script identity', () => {
  const before = route('a', 300, 200)
  const after = route('a', 2400, 2300)
  const identity = stableHash('identical normalized JavaScript')
  before.browser.firstViewScriptIdentity = identity
  after.browser.firstViewScriptIdentity = identity
  assert.equal(compare([before], [after])[0].status, 'passed')
  after.browser.first.resources.js.bytes.bytes += 1
  assert.equal(compare([before], [after])[0].status, 'failed')
  after.browser.first.resources.js.bytes.bytes -= 1
  after.browser.firstViewScriptIdentity = stableHash('changed script')
  assert.equal(compare([before], [after])[0].status, 'failed')
})

test('Landing uses the same 2 KiB compressed growth tolerance', () => {
  const landing = (gzip, brotli) => {
    const sample = route('landing-home', gzip, brotli)
    return { ...sample, host: 'landing', conditions: { ...sample.conditions, host: 'landing' } }
  }
  const before = [landing(300, 200)]
  assert.equal(compare(before, [landing(300, 2248)])[0].status, 'passed')
  assert.equal(compare(before, [landing(300, 2249)])[0].status, 'failed')
  assert.equal(compare(before, [landing(2349, 2248)])[0].status, 'failed')
})

test('incompatible conditions, absent measurements and absent zero graph cannot pass', () => {
  const first = route('a', 300, 200)
  const changed = route('a', 100, 100, { compression: 2 })
  const [unknown] = compare([first], [changed])
  assert.equal(unknown.status, 'unmeasured')
  assert.equal(unknown.delta, null)
  const [unattributed] = compare(
    [first],
    [{ ...first, attribution: { zeroBuild: false, status: 'unresolved' } }],
  )
  assert.equal(unattributed.status, 'unmeasured')
})

test('missing required routes and interactions keep otherwise identical report rows unmeasured', () => {
  const same = route('a', 300, 200)
  const [first, missing] = compare(
    [same],
    [same],
    [{ id: 'a', path: '/a', requiredInteractions: ['save-and-reload'] }, { id: 'missing' }],
  )
  assert.equal(first.status, 'unmeasured')
  assert.match(first.reasons.join(), /required browser interactions/)
  assert.equal(missing.status, 'unmeasured')
  const exercised = {
    ...same,
    browser: {
      ...same.browser,
      interactionEvidence: 'measured',
      interactions: [{ id: 'save-and-reload', status: 'passed' }],
    },
  }
  assert.equal(
    compare(
      [exercised],
      [exercised],
      [{ id: 'a', path: '/a', requiredInteractions: ['save-and-reload'] }],
    )[0].status,
    'passed',
  )
})

test('changed tool, malformed route digest or edited browser bytes invalidate report provenance', () => {
  const valid = report([route('a', 300, 200)], 'valid')
  assert.equal(validateBundleReport(valid, toolFingerprint), true)
  const cases = [
    { ...valid, toolFingerprint: stableHash('another tool') },
    { ...valid, routes: [{ ...valid.routes[0], inputHash: 'invalid' }] },
    { ...valid, upstream: [{ ...valid.upstream[0], snapshotId: stableHash('other revision') }] },
    { ...valid, routes: [valid.routes[0], valid.routes[0]] },
  ]
  const edited = structuredClone(valid)
  edited.routes[0].browser.first.resources.js.bytes.gzipBytes = 1
  cases.push(edited)
  for (const candidate of cases) {
    assert.equal(validateBundleReport(candidate, toolFingerprint), false)
    assert.equal(
      compareRoutes(valid, candidate, { toolFingerprint, requiredRoutes: [] })[0].status,
      'unmeasured',
    )
  }
})

test('site build plugin changes belong to the product snapshot and reject older zero builds', () => {
  const plugin = 'frontend/icons/scripts/site-build.ts'
  const oldFiles = new Map([[plugin, stableHash('previous chunk policy')]])
  const files = new Map([[plugin, stableHash('changed chunk policy')]])
  const snapshotId = sourceSnapshotId(files)
  const previousSnapshotId = sourceSnapshotId(oldFiles)
  assert.notEqual(snapshotId, previousSnapshotId)

  const snapshot = { files, snapshotId }
  assert.doesNotThrow(() =>
    checkBuildSnapshots(snapshot, { files: Object.fromEntries(files), snapshotId }),
  )
  for (const id of [snapshotId, previousSnapshotId]) {
    assert.throws(
      () => checkBuildSnapshots(snapshot, { files: Object.fromEntries(oldFiles), snapshotId: id }),
      /Zero-reference graph inputs differ/,
    )
  }
  assert.throws(
    () => checkBuildSnapshots({ files, snapshotId: previousSnapshotId }, null),
    /Source snapshot manifest does not match/,
  )
})

test('usage and coverage inputs must be reproducible for the frozen source and active scan rules', async () => {
  const files = new Map([['frontend/core/ui/Example.tsx', stableHash('consumer')]])
  const snapshot = {
    files,
    deleted: new Set(),
    snapshotId: sourceSnapshotId(files),
    commit: 'test',
  }
  const selected = 'phosphor'
  const providers = { phosphor: { total: 1, covered: 1, entries: [] } }
  const coverage = {
    ...(await coverageMetadata(selected, providers, snapshot)),
    selected,
    providers,
  }
  const usage = usageReportMetadata(snapshot)
  const valid = await checkBundleUpstream(snapshot, { usage, coverage })
  assert.deepEqual(
    valid.map(({ reportType }) => reportType),
    ['usage', 'coverage'],
  )

  await assert.rejects(
    checkBundleUpstream(snapshot, { usage: { ...usage, inputHash: stableHash('old scan rules') } }),
    /usage report does not match/,
  )
  await assert.rejects(
    checkBundleUpstream(snapshot, {
      coverage: { ...coverage, providers: { phosphor: { ...providers.phosphor, covered: 0 } } },
    }),
    /coverage report does not match/,
  )
})

test('matches a brand sprite by both output path and exact response bytes', () => {
  const url = 'https://example.invalid/icons/logos.sprite.svg'
  const asset = { file: 'icons/logos.sprite.svg', type: 'asset', sha256: 'brand' }
  const compare = (sha256) =>
    attributeSystemRequests({
      route: { browser: { trace: [{ url, phase: 'first', resource: 'sprite', sha256 }] } },
      files: [asset],
      zeroFiles: [],
    })
  assert.equal(compare('brand').requests[0].role, 'brand')
  assert.equal(compare('brand').independentRequests, 0)
  assert.equal(compare('unexpected').status, 'unresolved')
})

test('only unchanged, Rich Editor-owned Lucide modules are excluded from the system provider gate', () => {
  const iconId =
    'node_modules/.pnpm/lucide-react@0.542.0_react@19/node_modules/lucide-react/dist/esm/icons/save.js'
  const dependency = module(iconId)
  const baselineGraph = { files: [chunk('before', [dependency])] }
  const files = [chunk('after', [dependency])]
  const editor = 'node_modules/@groupher/rich-editor/dist/editor.js'
  const inherited = inspectApproach({
    files,
    host: 'workspace',
    baselineGraph,
    providerProvenance: { [iconId]: [editor] },
  })
  assert.deepEqual(inherited.forbidden, [])
  assert.deepEqual(inherited.preexistingThirdParty[0].importers, [editor])
  for (const providerProvenance of [
    {},
    { [iconId]: ['frontend/icons/site/provider.ts'] },
    { [iconId]: [editor, 'frontend/icons/site/provider.ts'] },
  ]) {
    assert.deepEqual(
      inspectApproach({ files, host: 'workspace', baselineGraph, providerProvenance }).forbidden,
      [iconId],
    )
  }
  assert.deepEqual(
    inspectApproach({
      files,
      host: 'workspace',
      baselineGraph: { files: [chunk('before', [{ ...dependency, bytes: 16 }])] },
      providerProvenance: { [iconId]: [editor] },
    }).forbidden,
    [iconId],
  )
})

test('the same application entry remains attributable when the zero build repartitions modules', () => {
  const entry = { entry: true, facade: 'node_modules/@tanstack/react-start/client.tsx' }
  const initial = chunk('shared', [business, glyph, module('frontend/workspace/src/settings.ts')])
  const noIcons = chunk('zero', [business])
  const result = attributeSystemRequests({
    route: { host: 'workspace', browser: { trace: [trace[0]] } },
    files: [{ ...initial, ...entry }],
    zeroFiles: [{ ...noIcons, ...entry }],
  })
  assert.equal(result.status, 'measured')
  assert.equal(result.requests[0].role, 'shared')

  const newMixed = attributeSystemRequests({
    route: { host: 'workspace', browser: { trace: [trace[0]] } },
    files: [initial],
    zeroFiles: [noIcons],
  })
  assert.equal(newMixed.status, 'unresolved')
})
