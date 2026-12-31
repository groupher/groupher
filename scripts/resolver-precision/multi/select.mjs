const valid = value => typeof value === 'string' && value.trim().length > 0
const check = (condition, reason) => {
  if (!condition) throw new Error(reason)
}

function canonical(value) {
  if (value === null || typeof value === 'boolean' || typeof value === 'string' ||
      Number.isFinite(value)) return value
  if (Array.isArray(value)) return value.map(canonical)
  check(value && Object.getPrototypeOf(value) === Object.prototype, 'params')
  return Object.fromEntries(Object.keys(value).sort().map(key => [key, canonical(value[key])]))
}

function path(value) {
  return valid(value) && !value.includes('\\') && !value.includes('\0') &&
    value.split('/').every(part => part && part !== '.' && part !== '..')
}

/** 校验环境、路径及参数后生成完整测试身份，保留同名用例的不同实例。 */
export function identity({env, file, module, name, params}) {
  check([env, module, name].every(valid) && path(file), 'identity')
  return JSON.stringify([env, file, module, name, canonical(params)])
}

const fileKey = ({env, file}) => JSON.stringify([env, file])
const pair = ({before, after}) => {
  check([before, after].every(value => value === null || path(value)) && (before || after), 'path')
  return JSON.stringify([before, after])
}

function nodes(values) {
  check(Array.isArray(values) && values.every(valid), 'nodes')
  return values
}

// 校验已有闭包的充分条件。每条边都必须在合并后的集合上闭合。
function closure(edges, roots, affected) {
  if (affected !== undefined) {
    const result = new Set(nodes(affected))
    check([...roots].every(root => result.has(root)) &&
      edges.every(([caller, callee]) => !result.has(callee) || result.has(caller)), 'open-closure')
    return result
  }
  // 没有预计算结果时，在同一份边清单上做多源传播。
  const callers = new Map()
  for (const [caller, callee] of edges) {
    if (!callers.has(callee)) callers.set(callee, [])
    callers.get(callee).push(caller)
  }
  const result = new Set(roots)
  for (const node of result) {
    for (const caller of callers.get(node) ?? []) result.add(caller)
  }
  return result
}

function localScopes(scopes, changes, edges, bindings, files, history) {
  const owners = new Map()
  const domains = new Map()
  const fileOwners = new Map()
  for (const scope of scopes) {
    const {id, independent, tests} = scope
    check(valid(id) && independent === true && !domains.has(id) &&
      Array.isArray(tests) && tests.length, 'scope')
    domains.set(id, new Set(tests.map(identity)))
    for (const node of nodes(scope.nodes)) {
      check(!owners.has(node), 'shared-node')
      owners.set(node, id)
    }
    for (const test of tests) {
      const key = fileKey(test)
      check(!fileOwners.has(key) || fileOwners.get(key) === id, 'shared-file')
      fileOwners.set(key, id)
      check(files.has(key) && files.get(key).every(row => domains.get(id).has(identity(row))), 'partial-file')
    }
  }
  for (const [caller, callee] of edges) {
    check(owners.get(caller) === owners.get(callee), 'cross-scope')
  }
  for (const {test, nodes: entries} of [...bindings, ...history]) {
    for (const node of entries) {
      check(owners.get(node) === fileOwners.get(fileKey(test)), 'cross-binding')
    }
  }
  for (const change of changes) {
    check(domains.has(change.scope) && change.nodes.every(node => owners.get(node) === change.scope), 'unscoped')
    for (const key of files.keys()) {
      if (JSON.parse(key)[1] === change.after) check(fileOwners.get(key) === change.scope, 'cross-file')
    }
  }
  return domains
}

/** 合并新旧依赖、原生范围和必测合同；证据不足时保留完整安全范围。 */
export function select(input) {
  const {tests} = input
  check(Array.isArray(tests) && tests.length, 'inventory')
  const inventory = new Map()
  const files = new Map()
  for (const test of tests) {
    const key = identity(test)
    check(!inventory.has(key), 'duplicate-identity')
    inventory.set(key, test)
    const file = fileKey(test)
    if (!files.has(file)) files.set(file, [])
    files.get(file).push(test)
  }

  const reasons = new Map()
  const priority = new Set()
  const fallbacks = []
  const impacted = new Set()
  const mark = (test, reason, first = false) => {
    const key = identity(test)
    check(inventory.has(key), 'missing-identity')
    if (!reasons.has(key)) reasons.set(key, new Set())
    reasons.get(key).add(reason)
    if (first) priority.add(fileKey(test))
  }

  let mode = 'precise'
  try {
    const {strategy = 'hybrid', base, head, step, proof, paths, changes, before, after,
      bindings = [], required = [], scopes = [], history, native, affected} = input
    check(['static', 'dynamic', 'hybrid'].includes(strategy) && valid(base) && valid(head) &&
      Number.isSafeInteger(step) && step >= 0, 'context')
    for (const field of ['inventory', 'patch', 'graph', 'bindings', 'contracts']) {
      check(proof?.[field] === true, 'proof-' + field)
    }
    check([paths, changes, before, after, bindings, required, scopes].every(Array.isArray), 'input')
    const pending = new Set(paths.map(pair))
    check(pending.size && pending.size === paths.length, 'patch')
    for (const side of ['before', 'after']) {
      const present = paths.map(item => item[side]).filter(Boolean)
      check(new Set(present).size === present.length, 'duplicate-path')
    }
    const roots = new Set()
    const changedFiles = new Set()
    for (const change of changes) {
      check(pending.delete(pair(change)) && (change.unknown === undefined || change.unknown === false) &&
        [true, false].includes(change.complete), 'change')
      const entries = nodes(change.nodes)
      for (const node of entries) roots.add(node)
      const direct = tests.filter(test => test.file === change.after)
      check(entries.length || (direct.length && change.before === change.after) ||
        (direct.length && change.before === null) || !change.complete, 'empty-change')
      if (change.before !== change.after && change.before) {
        check(!tests.some(test => test.file === change.before), 'old-test-file')
      }
      for (const test of direct) {
        changedFiles.add(fileKey(test))
        mark(test, 'changed:' + change.after, true)
      }
    }
    check(!pending.size, 'missing-change')
    for (const test of required) {
      check(inventory.has(identity(test)), 'missing-required')
      mark(test, 'required', true)
    }

    const edges = [...before, ...after]
    check(edges.every(edge => Array.isArray(edge) && edge.length === 2 && edge.every(valid)), 'edge')
    for (const node of closure(edges, roots, affected)) impacted.add(node)
    const bound = new Set()
    for (const {test, nodes: entries} of bindings) {
      const key = identity(test)
      check(inventory.has(key) && nodes(entries).length, 'binding')
      bound.add(key)
      for (const node of entries) {
        if (impacted.has(node)) mark(test, 'static:' + node, strategy === 'static')
      }
    }
    check(tests.every(test => bound.has(identity(test)) || changedFiles.has(fileKey(test))), 'missing-binding')

    if (native !== undefined) {
      check(native.complete === true && native.base === base && native.head === head &&
        Array.isArray(native.files), 'native')
      for (const file of native.files) {
        const rows = files.get(fileKey(file))
        check(rows, 'native-file')
        for (const test of rows) mark(test, 'native')
      }
    }
    let hits = []
    if (strategy !== 'static') {
      check(history?.complete === true && history.base === base &&
        Number.isSafeInteger(history.step) && history.step >= 0 && history.step < step &&
        Array.isArray(history.hits), 'history')
      hits = history.hits
      for (const {test, nodes: entries} of hits) {
        check(inventory.has(identity(test)), 'history-identity')
        for (const node of nodes(entries)) {
          if (impacted.has(node)) mark(test, 'dynamic:' + node, true)
        }
      }
    }
    if (changes.some(change => !change.complete) || scopes.length) {
      const domains = localScopes(scopes, changes, edges, bindings, files, hits)
      for (const change of changes.filter(change => !change.complete)) {
        fallbacks.push('scope:' + change.scope)
        for (const key of domains.get(change.scope)) mark(inventory.get(key), 'scope:' + change.scope)
      }
      if (fallbacks.length) mode = 'local'
    }
    check(reasons.size, 'empty-selection')
  } catch (error) {
    mode = 'full'
    fallbacks.push(error.message)
    for (const test of tests) mark(test, 'full')
  }

  const selectedFiles = new Set([...reasons.keys()].map(key => fileKey(inventory.get(key))))
  for (const key of selectedFiles) {
    for (const test of files.get(key)) {
      if (!reasons.has(identity(test))) mark(test, 'whole-file')
    }
  }
  const describe = keys => [...keys].sort().map(key => {
    const [env, file] = JSON.parse(key)
    return {env, file}
  })
  return {
    mode, requiresFull: mode === 'full', selected: tests.filter(test => reasons.has(identity(test))),
    files: describe(selectedFiles),
    first: describe(mode === 'precise' && priority.size ? priority : selectedFiles),
    reasons: Object.fromEntries([...reasons].map(([key, values]) => [key, [...values].sort()])),
    fallbacks: [...new Set(fallbacks)].sort(), impacted: [...impacted].sort(),
  }
}
