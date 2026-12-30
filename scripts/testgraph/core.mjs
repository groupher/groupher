import { digest } from '../verification/plan.mjs'
import { identity, select } from '../resolver-precision/multi/select.mjs'

const sha = value => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value)
const fileKey = ({env, file}) => JSON.stringify([env, file])

/** 复制输入并绑定工具版本与内容摘要，生成可核对的分析封套。 */
export function seal(input, version) {
  if (!sha(version)) throw new Error('version')
  const content = {schema: 1, version, input: structuredClone(input)}
  return {...content, digest: digest(content)}
}

function rejected(reason) {
  return {
    version: null, digest: null, tests: [], files: [], reasons: {}, impacted: [],
    unknown: [reason], invalidations: [reason], priority: [], native: null,
    counts: {hits: 0, unique: 0, expanded: 0},
  }
}

function scopeFiles(native, input, inventory) {
  const {base, head} = input
  if (native === undefined) return null
  if (native?.complete !== true || native.base !== base || native.head !== head ||
      !Array.isArray(native.files)) throw new Error('native')
  const known = new Set([...inventory.values()].map(fileKey))
  const keys = native.files.map(fileKey)
  if (new Set(keys).size !== keys.length || keys.some(key => !known.has(key))) {
    throw new Error('native-file')
  }
  return keys.sort().map(key => {
    const [env, file] = JSON.parse(key)
    return {env, file}
  })
}

function addScope(reasons, inventory, files, source) {
  const keys = new Set(files.map(fileKey))
  for (const [key, test] of inventory) {
    if (!keys.has(fileKey(test))) continue
    const list = reasons[key]
    list.push(source)
  }
}

function feedback(input, inventory, result) {
  const {history, base, step} = input
  if (history === undefined) return []
  if (history?.complete !== true || history.base !== base ||
      !Number.isSafeInteger(history.step) || history.step < 0 || history.step >= step ||
      !Array.isArray(history.hits)) throw new Error('history')
  const impacted = new Set(result.impacted)
  const files = new Map()
  for (const {test, nodes} of history.hits) {
    if (!inventory.has(identity(test)) || !Array.isArray(nodes) ||
        !nodes.length || !nodes.every(node => typeof node === 'string' && node.trim())) {
      throw new Error('history-identity')
    }
    if (nodes.some(node => impacted.has(node))) {
      files.set(fileKey(test), {env: test.env, file: test.file})
    }
  }
  return [...files.keys()].sort().map(key => files.get(key))
}

/** 保留原生下界和静态归因，动态命中只影响反馈顺序。 */
export function analyze(envelope, expected) {
  try {
    const {schema, version, input} = envelope
    if (schema !== 1 || expected.schema !== schema || !sha(version) ||
        expected.version !== version || expected.digest !== envelope.digest ||
        digest({schema, version, input}) !== envelope.digest) return rejected('stale-evidence')
    if (!sha(input.base) || !sha(input.head)) return rejected('snapshot')
    const inventory = new Map(input.tests.map(test => [identity(test), test]))
    if (inventory.size !== input.tests.length) return rejected('duplicate-identity')
    const unknown = []
    const invalidations = []
    let native = null
    let priority = []
    try {
      native = scopeFiles(input.native, input, inventory)
    } catch (error) {
      unknown.push(error.message)
      invalidations.push(error.message)
    }
    const scopes = new Map()
    if (native) scopes.set('native', native)
    if (input.xref !== undefined) {
      try {
        for (const side of ['before', 'after']) {
          const scope = input.xref[side]
          if (!scope || scope.source !== input[side === 'before' ? 'base' : 'head']) {
            throw new Error('xref-version')
          }
          scopes.set('xref:' + side, scopeFiles(scope, input, inventory))
        }
      } catch (error) {
        unknown.push(error.message)
        invalidations.push(error.message)
      }
    }
    const union = new Map()
    for (const files of scopes.values()) {
      for (const file of files) union.set(fileKey(file), file)
    }
    const lowerBound = {base: input.base, head: input.head, complete: true, files: [...union.values()]}
    const result = select({...input, strategy: 'static', native: lowerBound})
    for (const reasons of Object.values(result.reasons)) {
      const index = reasons.indexOf('native')
      if (index !== -1) reasons.splice(index, 1)
    }
    for (const [source, files] of scopes) addScope(result.reasons, inventory, files, source)
    if (result.requiresFull) unknown.push(...result.fallbacks)
    invalidations.push(...result.fallbacks)
    try {
      const hits = feedback(input, inventory, result)
      if (!unknown.length) priority = hits
    } catch (error) {
      invalidations.push(error.message)
    }
    const counts = {hits: 0, unique: 0, expanded: result.selected.length}
    for (const reasons of Object.values(result.reasons)) {
      const direct = reasons.filter(reason => !['whole-file', 'full'].includes(reason))
      counts.hits += direct.length
      if (direct.length) counts.unique++
    }
    return {
      version, digest: envelope.digest, tests: result.selected, files: result.files,
      reasons: result.reasons, impacted: result.impacted, unknown: [...new Set(unknown)],
      invalidations: [...new Set(invalidations)], priority, native, counts,
    }
  } catch (error) {
    return rejected(error.message || 'invalid-evidence')
  }
}
