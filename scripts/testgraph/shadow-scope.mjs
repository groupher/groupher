import { performance } from 'node:perf_hooks'

const all = ['interactions', 'messaging', 'monitor']
const unique = (values) => [...new Set(values)].sort()
const safe = (path) =>
  typeof path === 'string' &&
  path.length > 0 &&
  !path.startsWith('/') &&
  !/[\\\x00]/.test(path) &&
  path.split('/').every((part) => part && part !== '.' && part !== '..')
const testFile = (path) => /^(test|dev\/seed\/(cases\/)?__test__)\/.+_test\.exs$/.test(path)
const domainsOf = (file) => {
  if (/(?:^|\/)monitor(?:\/|[_.])/.test(file)) return ['monitor']
  if (/(?:^|\/)messaging(?:\/|[_.])/.test(file)) return ['messaging']
  if (/(?:^|\/)interactions?(?:\/|[_.])/.test(file)) return ['interactions']
  return []
}

/** 范围解释只增加提示，未知输入继续共用全三域扫描和原生安全合同。 */
export function shadowScope({ changed, snapshot } = {}) {
  const result = { scan: false, domains: [], directFiles: [], reasons: [], unknown: [] }
  if (!Array.isArray(changed) || changed.some((path) => !safe(path))) {
    return {
      ...result,
      scan: true,
      domains: [...all],
      reasons: ['unknown-scope-expansion'],
      unknown: ['invalid-changed-paths'],
    }
  }
  const files = unique(
    changed
      .filter((path) => path.startsWith('backend/api/'))
      .map((path) => path.slice('backend/api/'.length)),
  )
  if (!files.length) return { ...result, reasons: ['no-api-change'] }
  result.scan = true
  const knownTests = new Set(Array.isArray(snapshot?.tests) ? snapshot.tests.filter(safe) : [])
  let expand = false
  if (!snapshot?.files || !Array.isArray(snapshot?.tests)) {
    result.unknown.push('missing-current-inventory')
    expand = true
  }
  for (const file of files) {
    const domains = domainsOf(file)
    result.domains.push(...domains)
    if (testFile(file)) {
      result.reasons.push('changed-test')
      if (knownTests.has(file) && Object.hasOwn(snapshot?.files ?? {}, file))
        result.directFiles.push(file)
      else {
        result.unknown.push('changed-test-not-in-current-inventory:' + file)
        expand = true
      }
    }
    if (
      /^(config|priv|scripts|dev)\//.test(file) ||
      /^(mix\.(exs|lock)|\.tool-versions)$/.test(file) ||
      /(?:^|\/)(support|helper|gate|lifecycle|command|outbox)(\/|\.)/.test(file) ||
      /^lib\/groupher_server_web\/(schema|router|endpoint|middleware)/.test(file) ||
      file === 'lib/groupher_server/cms.ex'
    ) {
      result.reasons.push('shared-dependency-expansion')
      expand = true
    }
    if (!domains.length) {
      result.unknown.push('unproved-domain-scope:' + file)
      expand = true
    }
  }
  if (unique(result.domains).length > 1) result.reasons.push('cross-domain-change')
  if (expand) result.domains = [...all]
  result.reasons.push(expand ? 'unknown-scope-expansion' : 'domain-change-hint')
  for (const name of ['domains', 'directFiles', 'reasons', 'unknown'])
    result[name] = unique(result[name])
  return result
}

/** 同步分项墙钟；未测量的项目没有字段，抛错的实际工作仍计入。 */
export function shadowMetrics() {
  const times = {}
  return {
    times,
    measure(name, fn) {
      if (
        !/^[a-zA-Z][a-zA-Z0-9_-]*$/.test(name) ||
        ['constructor', 'prototype'].includes(name) ||
        typeof fn !== 'function'
      )
        throw new Error('invalid-shadow-measurement')
      const start = performance.now()
      try {
        return fn()
      } finally {
        times[name] = (times[name] ?? 0) + performance.now() - start
      }
    },
  }
}

const sets = new Set([
  'files',
  'rawFiles',
  'requiredFiles',
  'directFiles',
  'directCallFiles',
  'targets',
  'reasons',
  'unknown',
  'methods',
])
const volatile = new Set(['analysisUs'])
function normalized(value, path = []) {
  if (Array.isArray(value)) {
    const rows = value.map((item, i) => normalized(item, [...path, String(i)]))
    return sets.has(path.at(-1))
      ? rows.sort((a, b) => JSON.stringify(a).localeCompare(JSON.stringify(b)))
      : rows
  }
  if (value && typeof value === 'object') {
    return Object.fromEntries(
      Object.keys(value)
        .sort()
        .filter((name) => {
          if (volatile.has(name)) return false
          if (path.length === 0 && ['runId', 'scanMs'].includes(name)) return false
          if (path.join('.') === 'analysis' && name === 'timings') return false
          if (
            path.join('.') === 'analysis.cache' &&
            ['baseline', 'current'].includes(name) &&
            ['hit', 'miss', 'disabled'].includes(value[name])
          )
            return false
          return true
        })
        .map((name) => [name, normalized(value[name], [...path, name])]),
    )
  }
  return value
}

/** 比较预测语义而非冷热运行元数据；重复集合项和路径顺序不被抹平。 */
export function comparePredictions(cold, hot) {
  if (
    !cold ||
    !hot ||
    typeof cold !== 'object' ||
    typeof hot !== 'object' ||
    Array.isArray(cold) ||
    Array.isArray(hot)
  )
    return { equal: false, differences: ['$invalid-prediction'] }
  const differences = []
  const visit = (a, b, path) => {
    if (JSON.stringify(a) === JSON.stringify(b)) return
    if (
      a &&
      b &&
      typeof a === 'object' &&
      typeof b === 'object' &&
      !Array.isArray(a) &&
      !Array.isArray(b)
    ) {
      for (const name of unique([...Object.keys(a), ...Object.keys(b)]))
        visit(a[name], b[name], path ? path + '.' + name : name)
    } else differences.push(path || '$')
  }
  visit(normalized(cold), normalized(hot), '')
  return { equal: differences.length === 0, differences }
}
