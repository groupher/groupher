import { LOGO_SPRITE_PATH } from '../logos/sprite-path.ts'
import { validateBundleReport } from './bundle-provenance.mjs'
import { stableHash } from './snapshot.mjs'

const systemModule = /^frontend\/icons\/(?:site\/|generated\/(?:react\/site|svg\/site)\/)/
const geometryModule =
  /^frontend\/icons\/(?:site\/generated\/geometry\/|generated\/(?:react\/site\/geometry|svg\/site)\/)/
const geometryConsumer = /\?groupher-icon-consumer=[a-f0-9]{12}$/
const bundledProvider =
  /(?:^|\/)node_modules\/(?:@phosphor-icons|@fortawesome|@heroicons|lucide-react)(?:\/|$)/
const galleryModule = /^frontend\/icons\/app\//
const landingBrotliToleranceBytes = 128

function sizeDelta(before, after) {
  return {
    bytes: after.bytes - before.bytes,
    gzipBytes: after.gzipBytes - before.gzipBytes,
    brotliBytes: after.brotliBytes - before.brotliBytes,
  }
}

const reactModule = /(?:^|\/)node_modules\/(?:react|react-dom)(?:\/|$)/

const chunkIdentity = (chunk) =>
  stableHash(
    // A changed SVG often changes all downstream content hashes. Ignore filenames here.
    [
      chunk.facade,
      chunk.exports,
      chunk.modules.map((module) => module.id).filter((id) => !systemModule.test(id)),
    ],
  )

function activeModules(entry) {
  return entry.modules.filter((module) => module.bytes > 0)
}

function correspondingAppEntry(chunk, zeroFiles, host) {
  if (!chunk.entry || !chunk.facade) return false
  const candidates = zeroFiles.filter(
    (file) => file.type === 'chunk' && file.entry && file.facade === chunk.facade,
  )
  if (candidates.length !== 1) return false
  const zeroAppModules = new Set(activeModules(candidates[0]).map((module) => module.id))
  return activeModules(chunk).some(
    ({ id }) => id.startsWith(`frontend/${host}/src/`) && zeroAppModules.has(id),
  )
}

export function inspectApproach({ files, host, providerProvenance = {}, baselineGraph }) {
  const chunks = files.filter((file) => file.type === 'chunk')
  const ownModules = chunks.flatMap(activeModules)
  const original = new Map(
    (baselineGraph?.files ?? [])
      .filter((file) => file.type === 'chunk')
      .flatMap(activeModules)
      .map((module) => [module.id, module.bytes]),
  )
  const thirdParty = new Map()
  function knownEditorDependency(module) {
    const importers = providerProvenance[module.id]
    if (
      !/(?:^|\/)lucide-react@0\.542\.0(?:_|\/)/.test(module.id) ||
      original.get(module.id) !== module.bytes ||
      !importers?.length ||
      importers.some((id) => !/\/@groupher\/rich-editor\/dist\//.test(id))
    )
      return false
    thirdParty.set(module.id, { id: module.id, bytes: module.bytes, importers })
    return true
  }
  const forbidden = ownModules.filter(
    (module) =>
      galleryModule.test(module.id) ||
      (bundledProvider.test(module.id) && !knownEditorDependency(module)) ||
      (host === 'widget' && reactModule.test(module.id)),
  )
  return {
    forbidden: [...new Set(forbidden.map((module) => module.id))].sort(),
    glyphs: [
      ...new Set(
        ownModules
          .map((module) => module.id)
          .filter((id) => geometryModule.test(id))
          .map((id) => id.replace(geometryConsumer, '')),
      ),
    ].sort(),
    ...(thirdParty.size > 0 ? { preexistingThirdParty: [...thirdParty.values()] } : {}),
  }
}

function relevantRequests(route) {
  return route.browser.trace.filter((request) =>
    ['js', 'svg', 'sprite', 'font'].includes(request.resource),
  )
}

/**
 * Classifies chunks by production module composition and a zero-system-reference build.
 * Independent resources require reviewed provenance when initiator/module data cannot resolve their use.
 */
export function attributeSystemRequests({
  route,
  files,
  zeroFiles,
  resourceRoles = {},
  textFontHashes = new Set(),
  iconInventory,
}) {
  const byHash = new Map(
    files.filter((file) => file.type === 'chunk').map((file) => [file.sha256, file]),
  )
  const logoSprite = files.find(
    (file) => file.type === 'asset' && file.file === LOGO_SPRITE_PATH.slice(1),
  )
  const withoutIcons = new Set(
    (zeroFiles ?? []).filter((file) => file.type === 'chunk').map(chunkIdentity),
  )
  const zeroAvailable = Array.isArray(zeroFiles)
  const results = []
  for (const request of relevantRequests(route)) {
    const chunk = byHash.get(request.sha256)
    const pathname = new URL(request.url).pathname
    const resource = pathname.startsWith('/icons/') ? pathname.slice('/icons'.length) : undefined
    const frozen = iconInventory?.[resource]
    const reviewed = resourceRoles[request.url]
    let role = reviewed?.role ?? 'unresolved'
    let evidence = reviewed?.evidence ?? 'no reviewed resource reference'
    if (frozen && request.sha256 !== frozen) {
      role = 'unresolved'
      evidence = 'response does not match the frozen Icons asset'
    } else if (request.resource === 'font' && textFontHashes.has(request.sha256)) {
      role = 'other'
      evidence = 'Response matches a reviewed Landing text font'
    } else if (frozen && resource === '/logos.sprite.svg') {
      role = 'brand'
      evidence = 'fixed brand sprite matches the frozen Icons asset'
    } else if (frozen && resource.startsWith('/site/')) {
      role = 'system'
      evidence = 'separate system icon request matches the frozen Icons asset'
    } else if (frozen && /^\/(?:phosphor|lucide|fa|heroicons|devicon)[/.]/.test(resource)) {
      role = 'user-selected'
      evidence = 'user-selectable icon matches the frozen Icons asset'
    } else if (chunk) {
      const modules = activeModules(chunk)
      const iconModules = modules.filter((module) => systemModule.test(module.id))
      if (iconModules.length === 0) {
        role = 'other'
        evidence = 'chunk module graph contains no system icons'
      } else if (!zeroAvailable) {
        role = 'unresolved'
        evidence = 'system glyphs found, zero-reference graph unavailable'
      } else if (withoutIcons.has(chunkIdentity(chunk))) {
        role = 'shared'
        evidence = 'non-icon module composition also present in the zero-reference build'
      } else if (correspondingAppEntry(chunk, zeroFiles, route.host)) {
        role = 'shared'
        evidence =
          'same Vite application entry facade and rendered host source in the zero-reference graph'
      } else if (iconModules.length === modules.length) {
        role = 'system'
        evidence =
          'chunk exclusively contains system modules and is absent in the zero-reference build'
      } else {
        role = 'unresolved'
        evidence = 'mixed chunk lacks an equivalent in the zero-reference graph'
      }
    } else if (
      logoSprite &&
      request.sha256 === logoSprite.sha256 &&
      new URL(request.url).pathname === LOGO_SPRITE_PATH
    ) {
      role = 'brand'
      evidence = 'fixed brand sprite matches the emitted production asset'
    }
    results.push({
      url: request.url,
      phase: request.phase,
      resource: request.resource,
      role,
      evidence,
    })
  }
  return {
    status: results.some((row) => row.role === 'unresolved') ? 'unresolved' : 'measured',
    independentRequests: results.filter((row) => row.role === 'system').length,
    requests: results,
    zeroBuild: zeroAvailable,
  }
}

function measuredInteractions(route, required) {
  if (!required.length) return true
  return (
    route?.browser?.interactionEvidence === 'measured' &&
    required.every((id) =>
      route.browser.interactions?.some((step) => step.id === id && step.status === 'passed'),
    )
  )
}

export function compareRoutes(baseline, candidate, { toolFingerprint, requiredRoutes }) {
  const before = new Map((baseline.routes ?? []).map((route) => [route.id, route]))
  const after = new Map((candidate.routes ?? []).map((route) => [route.id, route]))
  const required = new Map(requiredRoutes.map((route) => [route.id, route]))
  const trustedBaseline = validateBundleReport(baseline, toolFingerprint)
  const trustedCandidate = validateBundleReport(candidate, toolFingerprint)
  const ids = new Set([...required.keys(), ...before.keys(), ...after.keys()])
  return [...ids].sort().map((id) => {
    const initial = before.get(id)
    const final = after.get(id)
    const reasons = []
    if (!trustedBaseline)
      reasons.push('baseline evidence does not match current measurement inputs')
    if (!trustedCandidate)
      reasons.push('candidate evidence does not match current measurement inputs')
    const initialBytes = initial?.browser?.first?.resources?.js?.bytes ?? null
    const finalBytes = final?.browser?.first?.resources?.js?.bytes ?? null
    const expected = required.get(id)
    const steps = expected?.requiredInteractions ?? final?.conditions?.requiredInteractions ?? []
    if (expected && (initial?.path !== expected.path || final?.path !== expected.path))
      reasons.push('route absent from the declared path')
    if (!measuredInteractions(initial, steps) || !measuredInteractions(final, steps))
      reasons.push('required browser interactions unmeasured')
    const matchingConditions =
      initial?.conditions &&
      final?.conditions &&
      initial.comparisonHash === stableHash(initial.conditions) &&
      initial.comparisonHash === final.comparisonHash &&
      final.comparisonHash === stableHash(final.conditions)
    if (!matchingConditions) reasons.push('route missing or comparison conditions differ')

    const measured =
      ['measured', 'unmeasured'].includes(initial?.browser?.status) &&
      ['measured', 'unmeasured'].includes(final?.browser?.status)
    if (!measured || !initialBytes || !finalBytes)
      reasons.push('complete cold browser JS measurement missing')
    if (!initial?.buildVerified || !final?.buildVerified)
      reasons.push('production response provenance unverified')
    if (
      !final?.attribution?.zeroBuild ||
      !final?.inputs?.zero ||
      final.attribution.status !== 'measured'
    ) {
      reasons.push('system request attribution unresolved')
    }
    if (
      !final?.moduleAudit?.coverageVerified ||
      !Array.isArray(final?.inputs?.expectedGlyphs) ||
      !['usage', 'coverage'].every((reportType) =>
        candidate.upstream?.some((input) => input.reportType === reportType),
      )
    ) {
      reasons.push('unused system geometry audit missing')
    }

    const delta =
      matchingConditions && measured && initialBytes && finalBytes
        ? sizeDelta(initialBytes, finalBytes)
        : null
    const staticDelta =
      matchingConditions && initial.staticGraph && final.staticGraph
        ? sizeDelta(initial.staticGraph.js, final.staticGraph.js)
        : null
    const regressions = []
    const sameFirstViewJs =
      delta?.bytes === 0 &&
      /^[a-f0-9]{64}$/.test(initial?.browser?.firstViewScriptIdentity) &&
      initial.browser.firstViewScriptIdentity === final?.browser?.firstViewScriptIdentity
    if (delta?.gzipBytes > 0 && !sameFirstViewJs)
      regressions.push('first-view gzip JavaScript grew')
    const brotliTolerance = final?.host === 'landing' ? landingBrotliToleranceBytes : 0
    if (delta?.brotliBytes > brotliTolerance && !sameFirstViewJs)
      regressions.push('first-view Brotli JavaScript grew')
    if (final?.attribution?.independentRequests > 0)
      regressions.push('independent system icon request')
    if (final?.moduleAudit?.forbidden?.length)
      regressions.push('forbidden modules present in product JS')
    if (final?.moduleAudit?.unexpectedGlyphs?.length)
      regressions.push('unused icon geometry present in product JS')
    return {
      id,
      host: final?.host ?? initial?.host,
      status:
        trustedBaseline && trustedCandidate && regressions.length
          ? 'failed'
          : reasons.length
            ? 'unmeasured'
            : 'passed',
      before: initialBytes,
      after: finalBytes,
      delta,
      staticDelta,
      sameFirstViewJs,
      independentRequests:
        final?.attribution?.status === 'measured' ? final.attribution.independentRequests : null,
      reasons: [...reasons, ...regressions],
      ...(matchingConditions
        ? {}
        : { beforeConditions: initial?.conditions, afterConditions: final?.conditions }),
    }
  })
}
