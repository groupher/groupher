import { posix } from 'node:path'
import { digest, makePlan } from '../scenarios/select.mjs'

const unique = (values) => [...new Set(values)].sort()
const beneath = (file, prefix) => file === prefix || file.startsWith(prefix + '/')
const check = (ok, reason) => {
  if (!ok) throw new Error(reason)
}

/** 将完整原生浏览器执行凭证与显式登记、静态 import 提示分别核对；始终保留全量义务。 */
export function browserEvidence({ plan, report, entries, files, sources, comparison, discovery }) {
  check(
    plan.candidate === report.commit &&
      plan.revision === report.revision &&
      plan.id === report.plan,
    'report-binding-drift',
  )
  check(report.mode === 'full' && report.status === 0, 'not-successful-native-full')
  check(
    discovery?.commit === report.commit &&
      Array.isArray(discovery.tests) &&
      discovery.artifact === digest(discovery.tests),
    'missing-or-invalid-native-discovery',
  )
  const units = { e2e: new Map(discovery.tests.map((row) => [row.key, { source: row.source }])) }
  check(units.e2e.size === discovery.tests.length, 'duplicate-native-discovery')
  const keys = [...units.e2e.keys()].sort()
  const registryKeys = unique(entries.flatMap((entry) => entry.checks.e2e?.tests ?? []))
  check(digest(keys) === digest(registryKeys), 'registry-full-inventory-mismatch')
  check(report.artifact === digest(report.samples), 'native-artifact-drift')
  check(keys.length > 0 && report.samples.length === keys.length, 'incomplete-native-coverage')
  check(
    digest(report.samples.map((row) => row.key).sort()) === digest(keys),
    'native-identity-drift',
  )
  for (const row of report.samples) {
    check(row.status === 'passed' && row.attempt === 0, 'failed-or-retried-native-sample')
    check(units.e2e.get(row.key).source.replace(/:\d+$/, '') === row.file, 'native-source-drift')
  }
  const resolveImport = (from, target) => {
    if (!target.startsWith('.')) return null
    const path = posix.normalize(posix.join(posix.dirname(from), target))
    return (
      [
        path,
        ...['.ts', '.tsx', '.js', '.mjs', '/index.ts', '/index.tsx'].map((s) => path + s),
      ].find((path) => Object.hasOwn(sources, path)) ?? null
    )
  }
  const mapping = Object.fromEntries(
    keys.map((key) => {
      const source = 'frontend/e2e/scenarios/' + units.e2e.get(key).source.replace(/:\d+$/, '')
      const visited = new Set(),
        unresolved = []
      const visit = (file) => {
        if (visited.has(file)) return
        visited.add(file)
        if (!Object.hasOwn(sources, file)) {
          unresolved.push({ from: file, reason: 'missing-source' })
          return
        }
        // 仅识别字面量 import/export/require；不将静态提示视为动态执行覆盖。
        for (const match of sources[file].matchAll(
          /(?:\bfrom\s*|\bimport\s*\(|\brequire\s*\(|\bimport\s*)['"]([^'"]+)['"]/g,
        )) {
          const target = match[1]
          const resolved = resolveImport(file, target)
          if (resolved) visit(resolved)
          else if (target.startsWith('.') || target.startsWith('@/') || target.startsWith('~/'))
            unresolved.push({ from: file, target, reason: 'unresolved-import' })
        }
        if (/\b(?:import|require)\s*\(\s*[^'"\s]/.test(sources[file]))
          unresolved.push({ from: file, reason: 'nonliteral-import' })
      }
      visit(source)
      const owners = entries.filter((entry) => entry.checks.e2e?.tests.includes(key))
      return [
        key,
        {
          source,
          registryOwners: owners.map((entry) => entry.id).sort(),
          declaredTriggers: unique(owners.flatMap((entry) => entry.triggers ?? [])),
          staticImports: [...visited].sort(),
          unresolved,
        },
      ]
    }),
  )
  const selected = makePlan({ entries, units, files, checks: ['e2e'] })
  const selectorKeys = Object.keys(selected.selected.e2e ?? {}).sort()
  const staticHits = keys.filter((key) =>
    files.some((file) => mapping[key].staticImports.includes(file)),
  )
  const declaredHits = keys.filter((key) =>
    files.some((file) => mapping[key].declaredTriggers.some((p) => beneath(file, p))),
  )
  const hintKeys = unique([...selectorKeys, ...staticHits, ...declaredHits])
  const directSpecOnlyKeys = keys.filter((key) => files.includes(mapping[key].source))
  const dependencyHintKeys = unique([...staticHits, ...declaredHits])
  const omitted = keys.filter((key) => !hintKeys.includes(key))
  const unknownFiles = files.filter(
    (file) =>
      !/^(docs\/|.*\.md$)/.test(file) &&
      !Object.values(mapping).some(
        (row) =>
          row.staticImports.includes(file) || row.declaredTriggers.some((p) => beneath(file, p)),
      ) &&
      !Object.keys(makePlan({ entries, units, files: [file], checks: ['e2e'] }).selected.e2e ?? {})
        .length,
  )
  const samples = report.samples
  return {
    version: 1,
    feedbackOnly: true,
    requiresFull: true,
    comparison,
    binding: {
      base: plan.baseline,
      candidate: plan.candidate,
      plan: plan.id,
      nativeRun: report.run,
      attempt: report.attempt,
      planDigest: digest(plan),
      reportDigest: digest(report),
      registryDigest: digest(entries),
      sourceDigest: digest(sources),
      changedDigest: digest(files),
    },
    native: {
      independentlyRegisteredKeys: registryKeys,
      fullCount: keys.length,
      passed: samples.length,
      workers: report.workers,
      retries: 0,
      browserWallMs: report.durationMs,
      cumulativeTestMs: samples.reduce((n, row) => n + row.durationMs, 0),
    },
    dependencyMapping: {
      provenance: [
        'scenario registry owners and explicit triggers',
        'literal source import closure',
        'existing scenario selector rules',
      ],
      mapping,
      runtimeDependencyCoverage: 'unobserved',
    },
    shadow: {
      files,
      selectorKeys,
      staticHits,
      declaredHits,
      hintKeys,
      omitted,
      unknownFiles,
      directSpecOnlyKeys,
      specOnlyMissedPositiveDependencies: staticHits.filter(
        (key) => !directSpecOnlyKeys.includes(key),
      ),
      dependencyHintsOnly: {
        keys: dependencyHintKeys,
        omittedObservedCumulativeMs: samples
          .filter((row) => !dependencyHintKeys.includes(row.key))
          .reduce((n, row) => n + row.durationMs, 0),
        causalCompleteness: 'unproven',
        measuredSavingsMs: 0,
        wallClockSavingsMs: null,
      },
      selectedWithoutNativeObservation: hintKeys.filter((key) => !keys.includes(key)),
      missedAffectedTests: 'unknown: passing full tests do not establish causal independence',
      omittedObservedCumulativeMs: samples
        .filter((row) => omitted.includes(row.key))
        .reduce((n, row) => n + row.durationMs, 0),
      measuredSavingsMs: 0,
      wallClockSavingsMs: null,
      fallbackReasons: unique([
        'browser-runtime-dependency-coverage-unproven',
        ...(unknownFiles.length ? ['unmapped-changed-input'] : []),
        ...(Object.values(mapping).some((row) => row.unresolved.length)
          ? ['incomplete-static-import-map']
          : []),
      ]),
    },
    safeExecution: { mode: 'full', keys, count: keys.length },
  }
}
