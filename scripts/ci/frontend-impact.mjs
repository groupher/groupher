import { spawnSync, execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import path from 'node:path'
const digest = (value) => createHash('sha256').update(JSON.stringify(value)).digest('hex')
const sourceFile = /\.(?:[cm]?[jt]sx?)$/
const nativeTest = (file) => /^(?:frontend\/|backend\/auth\/|infra\/dev-gateway\/)/.test(file) && /\.test\.tsx?$/.test(file)
const roots = ['frontend', 'packages', 'backend/auth', 'infra/dev-gateway', 'scenarios/.bun-version', 'codegen.ts', 'package.json', 'pnpm-lock.yaml', 'backend/api/schema.graphql', 'backend/api/sdk/gql']
const graphInput = (file) => roots.some((root) => file.startsWith(root + '/'))

function snapshot(root, revision) {
  const names = execFileSync('git', ['ls-tree', '-rz', '--name-only', revision, '--', ...roots], { cwd: root, encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 }).split('\0').filter((file) => sourceFile.test(file) || /\.(?:gql|graphql)$/.test(file) || ['package.json', 'pnpm-lock.yaml'].includes(file) || file.endsWith('/package.json') || file === 'frontend/core/config/oxfmt.json' || file === 'scenarios/.bun-version' || /tsconfig.*\.json$/.test(file))
  const batch = spawnSync('git', ['cat-file', '--batch'], { cwd: root, input: names.map((file) => `${revision}:${file}\n`).join(''), maxBuffer: 128 * 1024 * 1024 })
  if (batch.status !== 0) throw Error('无法读取固定树的前端输入')
  const files = new Map(); let offset = 0
  for (const file of names) {
    const end = batch.stdout.indexOf(10, offset)
    const [object, type, rawSize] = batch.stdout.subarray(offset, end).toString().split(' ')
    const size = Number(rawSize)
    if (type !== 'blob' || !/^[0-9a-f]{40}$/.test(object) || !Number.isSafeInteger(size)) throw Error('无效固定树输入')
    const source = batch.stdout.subarray(end + 1, end + 1 + size).toString()
    files.set(file, { source, object }); offset = end + size + 2
  }
  return files
}

// 词法扫描只用于静态模块边；无法证明的动态模块入口会撤销选测。
function tokens(source) {
  let i = 0
  function scan(terminator = null) {
    const out = []
    while (i < source.length) {
      if (terminator && source[i] === terminator) { i++; return out }
      if (/\s/.test(source[i])) { i++; continue }
      if (source.startsWith('//', i)) { i = source.indexOf('\n', i); if (i < 0) { i = source.length; break }; continue }
      if (source.startsWith('/*', i)) { const end = source.indexOf('*/', i + 2); if (end < 0) throw Error('未闭合注释'); i = end + 2; continue }
      const c = source[i]
      if (c === '/' && (!out.length || ['=', '(', '[', '{', ':', ',', 'return', '=>', '?'].includes(out.at(-1).value))) {
        i++; let bracket = false, closed = false
        while (i < source.length) {
          if (source[i] === '\\') { i += 2; continue }
          if (source[i] === '[') bracket = true
          if (source[i] === ']') bracket = false
          if (source[i++] === '/' && !bracket) { closed = true; break }
        }
        if (!closed) throw Error('未闭合正则')
        while (/[a-z]/i.test(source[i] || '0')) i++
        out.push({ value: 'regex', type: 'regex' }); continue
      }
      if (c === '"' || c === "'" || c === '`') {
        let value = '', closed = false; const expressions = [], quote = c; i++
        while (i < source.length) {
          if (source[i] === '\\') { value += source.slice(i, i + 2); i += 2; continue }
          if (source[i] === quote) { i++; closed = true; break }
          if (quote === '`' && source.startsWith('${', i)) {
            i += 2; expressions.push(...scan('}')); continue
          }
          value += source[i++]
        }
        if (!closed) throw Error('未闭合字面量')
        out.push({ value, type: expressions.length ? 'template' : 'string' }, ...expressions)
        continue
      }
      if (c === '{') { i++; out.push({value:'{',type:'punctuation'}, ...scan('}'), {value:'}',type:'punctuation'}); continue }
      const word = /^[A-Za-z_$][\w$]*/.exec(source.slice(i))
      if (word) { out.push({ value: word[0], type: 'word' }); i += word[0].length }
      else { out.push({ value: c, type: 'punctuation' }); i++ }
    }
    if (terminator) throw Error('未闭合模板表达式')
    return out
  }
  return scan()
}

function imports(source) {
  const ts = tokens(source); const dependencies = []; const globs = []; const unknowns = []
  for (let i = 0; i < ts.length; i++) {
    const value = ts[i].value
    if (ts[i].type !== 'word') continue
    if (value === 'import' && ts[i + 1]?.value === '.') {
      if (ts[i + 2]?.value === 'meta' && ts[i + 3]?.value === '.' && ts[i + 4]?.value === 'glob') {
        let start = i + 5; while (start < ts.length && ts[start].value !== '(' && ts[start].value !== ';') start++
        if (ts[start + 1]?.type !== 'string') unknowns.push('dynamic-glob')
        else globs.push(ts[start + 1].value)
      }
      continue
    }
    if (['require', 'importActual', 'mock', 'doMock'].includes(value) && ts[i + 1]?.value === '(' || value === 'import' && ts[i + 1]?.value === '(') {
      if (ts[i + 2]?.type === 'string') dependencies.push(ts[i + 2].value)
      else unknowns.push('dynamic-module')
      continue
    }

  }
  return { dependencies: [...new Set(dependencies)], globs, unknowns }
}
const regexEscape = (value) => value.replace(/[.+?^${}()|[\]\\]/g, '\\$&')
const globExpression = (value) => {
  let expression = '^'
  for (let i = 0; i < value.length; i++) {
    if (value.slice(i, i + 3) === '**/') { expression += '(?:.*/)?'; i += 2 }
    else if (value.slice(i, i + 2) === '**') { expression += '.*'; i++ }
    else if (value[i] === '*') expression += '[^/]*'
    else if (value[i] === '?') expression += '[^/]'
    else expression += regexEscape(value[i])
  }
  return new RegExp(expression + '$')
}

// 只建模已审阅的 client preset：输出不执行文档模块，而由 SDL/选集生成静态值。
// 配置摘要变化必须重新审阅，不能执行 PR 的 codegen.ts 来取得生成合同。
const codegenContractHash = 'a04486ef00100fbb135a05df15bbf5df9ad68721162a749c9d9e66af6ed0da60'
function generatedContract(files) {
  const config = files.get('codegen.ts')?.source
  if (!config) return null
  if (createHash('sha256').update(config).digest('hex') !== codegenContractHash) throw Error('unsupported-codegen-contract')
  const manifest = JSON.parse(files.get('package.json')?.source || '{}')
  if (!files.has('pnpm-lock.yaml') || !files.has('backend/api/schema.graphql') ||
    manifest.devDependencies?.['@graphql-codegen/cli'] !== '8.0.0' ||
    manifest.devDependencies?.['@graphql-codegen/client-preset'] !== '7.0.1' ||
    manifest.devDependencies?.['@graphql-codegen/typescript'] !== '7.0.1' ||
    manifest.scripts?.['graphql:codegen:generate'] !== 'bun x --bun --no-install graphql-codegen --config codegen.ts && bun x --bun --no-install oxfmt -c frontend/core/config/oxfmt.json --ignore-path=/dev/null frontend/core/lib/graphql/generated/*.ts') throw Error('unproven-codegen-toolchain')
  const common = ['codegen.ts', 'package.json', 'frontend/core/package.json', 'pnpm-lock.yaml', 'backend/api/schema.graphql', 'frontend/core/config/oxfmt.json']
  // 摘要限定的配置只含静态单引号数组；SDK 的单层 brace glob 按正式配置展开。
  const documents = (name) => {
    const body = config.match(new RegExp(`export const ${name} = \\[([\\s\\S]*?)\\n\\]`))?.[1]
    if (!body) throw Error('unproven-codegen-documents')
    return [...new Set([...body.matchAll(/'([^']+)'/g)].flatMap(([, pattern]) => {
      const brace = pattern.match(/\{([^}]+)\}/)
      const patterns = brace ? brace[1].split(',').map((value) => pattern.replace(brace[0], value)) : [pattern]
      const matched = patterns.flatMap((value) => value.includes('*') ? [...files.keys()].filter((file) => globExpression(value).test(file)) : files.has(value) ? [value] : [])
      if (!matched.length) throw Error('missing-codegen-document')
      return matched
    }))].sort()
  }
  const shared = documents('sharedDocuments'), monitor = documents('monitorDocuments')
  const outputs = new Map()
  for (const [directory, inputs] of [['', shared], ['monitor/', monitor]])
    for (const name of ['index.ts', 'gql.ts', 'graphql.ts']) outputs.set(`frontend/core/lib/graphql/generated/${directory}${name}`, [...common, ...inputs])
  outputs.set('frontend/core/lib/graphql/generated/enums.ts', common)
  const inputs = [...new Set([...outputs.values()].flat())].sort()
  // 输出应由 CI 正式 codegen 产生；已入 Git 的实现不套用缺失生成物证明。
  if ([...outputs.keys()].some((file) => files.has(file)) || inputs.some((file) => !files.has(file))) throw Error('unproven-codegen-input-or-output')
  return { outputs, inputs, digest: digest(inputs.map((file) => [file, files.get(file).object])) }
}

function graph(files, generated) {
  const reverse = new Map(); const unknowns = []; const edges = []
  const config = JSON.parse(files.get('frontend/tsconfig.paths.json')?.source || '{}')
  const aliases = Object.entries(config.compilerOptions?.paths || {}).sort((a, b) => b[0].length - a[0].length)
  const packages = [...files].filter(([file]) => file.endsWith('/package.json')).map(([file, { source }]) => ({ directory: path.posix.dirname(file), manifest: JSON.parse(source) })).filter(({ manifest }) => manifest.name)
  const resolveFile = (base) => {
    const normalized = path.posix.normalize(base)
    const baseWithoutJs = normalized.replace(/\.[cm]?jsx?$/, '')
    return [normalized, ...[normalized, baseWithoutJs].flatMap((value) => ['.ts', '.tsx', '.js', '.jsx', '.mjs', '.cjs', '.d.ts', '/index.ts', '/index.tsx', '/index.js'].map((suffix) => value + suffix))].find((file) => files.has(file) || generated?.outputs.has(file))
  }
  const resolve = (file, specifier) => {
    if (specifier.startsWith('.')) return resolveFile(path.posix.join(path.posix.dirname(file), specifier)) || null
    for (const [alias, targets] of aliases) {
      const wildcard = alias.indexOf('*'); const prefix = wildcard < 0 ? alias : alias.slice(0, wildcard)
      if (wildcard < 0 ? specifier !== alias : !specifier.startsWith(prefix)) continue
      if (targets.length !== 1) return null
      return resolveFile(path.posix.join('frontend', targets[0].replace('*', specifier.slice(prefix.length)))) || null
    }
    if (specifier.startsWith('@/') || specifier.startsWith('~') || specifier.startsWith('@workspace/') || specifier.startsWith('@community/')) return null
    if (specifier.startsWith('#')) {
      const owner = packages.filter(({ directory }) => file.startsWith(directory + '/')).sort((a, b) => b.directory.length - a.directory.length)[0]
      const imported = owner?.manifest.imports?.[specifier]
      const target = typeof imported === 'string' ? imported : imported?.default
      return target && typeof target === 'string' ? resolveFile(path.posix.join(owner.directory, target)) || null : null
    }
    const workspace = packages.find(({ manifest }) => specifier === manifest.name || specifier.startsWith(manifest.name + '/'))
    if (workspace) {
      const subpath = specifier.slice(workspace.manifest.name.length)
      const exported = workspace.manifest.exports?.[subpath ? '.' + subpath : '.']
      const target = typeof exported === 'string' ? exported : !subpath ? workspace.manifest.module || workspace.manifest.main : '.' + subpath
      if (!target || typeof target !== 'string') return null
      return resolveFile(path.posix.join(workspace.directory, target)) || null
    }
    // 第三方依赖本轮没有变化；锁文件变化在入口直接全量回退。
    return false
  }
  for (const [file, { source }] of files) {
    if (!sourceFile.test(file)) continue
    let result
    try {
      if (!globalThis.Bun?.Transpiler) throw Error('pinned-bun-parser-unavailable')
      const parser = new Bun.Transpiler({ loader: file.endsWith('x') ? 'tsx' : 'ts', target: 'bun' })
      const transformed = parser.transformSync(source)
      const parsed = parser.scan(transformed)
      result = imports(transformed)
      result.dependencies = [...new Set([...result.dependencies, ...parsed.imports.map(({ path }) => path)])]
    } catch (error) { unknowns.push({ file, reason: error.message }); continue }
    if (result.dependencies.some((specifier) => /^(?:node:)?(?:fs|vm|child_process|module|worker_threads)(?:\/|$)/.test(specifier)) || /\beval\s*\(|new\s+(?:Function|Worker|SharedWorker)\s*\(|\bBun\s*\.|\bserviceWorker\s*\.\s*register\s*\(/.test(source)) result.unknowns.push('runtime-file-read-or-evaluation')
    result.unknowns.forEach((reason) => unknowns.push({ file, reason }))
    const dependencies = []
    for (const specifier of result.dependencies) {
      if (/\.(?:css|scss|svg|png|webp|woff2?|json|wgsl)(?:\?|$)/.test(specifier)) continue
      const dependency = resolve(file, specifier.split('?')[0])
      if (dependency === null) unknowns.push({ file, reason: 'unresolved-module', specifier })
      if (dependency) dependencies.push(dependency)
    }
    for (const glob of result.globs) {
      if (!glob.startsWith('.') || glob.includes('{') || glob.includes('!') || glob.includes('\\')) { unknowns.push({ file, reason: 'unsupported-glob', specifier: glob }); continue }
      const expression = globExpression(path.posix.normalize(path.posix.join(path.posix.dirname(file), glob)))
      dependencies.push(...[...files.keys()].filter((candidate) => expression.test(candidate)))
    }
    for (const dependency of new Set(dependencies)) {
      if (!reverse.has(dependency)) reverse.set(dependency, new Set())
      reverse.get(dependency).add(file); edges.push([file, dependency])
    }
  }
  for (const [output, inputs] of generated?.outputs || []) for (const input of inputs) {
    if (!reverse.has(input)) reverse.set(input, new Set())
    reverse.get(input).add(output); edges.push([output, input])
  }
  // 原生共享配置和setup均可能影响每个测试，配置加载的项目插件也参与闭包。
  for (const setup of ['frontend/core/vitest.setup.ts', 'frontend/core/vitest.config.mts'])
    if (files.has(setup)) for (const file of files.keys()) if (nativeTest(file)) { if (!reverse.has(setup)) reverse.set(setup, new Set()); reverse.get(setup).add(file); edges.push([file, setup]) }
  return { reverse, unknowns, digest: digest(edges.sort()), inputs: digest([...files].map(([file, { object }]) => [file, object])) }
}

/** 只授权可完整证明的应用源码静态闭包；双侧图或依赖语法有缺口即全量。 */
export function frontendImpact({ root, base, head, execution, changes }) {
  const started = performance.now(); const metrics = { snapshotMs: 0, graphMs: 0, closureMs: 0, totalMs: 0 }
  const evidence = { schema: 1, base, head, execution, changed: changes, reason: null, unknowns: [] }
  const full = (reason) => ({ files: ['full-suite'], evidence: { ...evidence, reason }, metrics: { ...metrics, totalMs: performance.now() - started } })
  const paths = changes.flatMap(({ paths }) => paths)
  if (!paths.length || paths.some((file) => !/^frontend\/(?:landing|workspace|community|apply|inspire-me)\/src\/.*\.[tj]sx?$/.test(file))) return full('shared-config-or-unproven-source-boundary')
  try {
    const beforeFiles = snapshot(root, base), afterFiles = snapshot(root, execution)
    metrics.snapshotMs = performance.now() - started
    const graphStarted = performance.now()
    const beforeGenerated = generatedContract(beforeFiles), afterGenerated = generatedContract(afterFiles)
    if (beforeGenerated?.digest !== afterGenerated?.digest) return full('codegen-input-drift')
    if (afterGenerated) evidence.generatedModules = { contractHash: codegenContractHash, inputsDigest: afterGenerated.digest, inputs: afterGenerated.inputs, outputs: [...afterGenerated.outputs.keys()] }
    const before = graph(beforeFiles, beforeGenerated), after = graph(afterFiles, afterGenerated)
    metrics.graphMs = performance.now() - graphStarted
    const closureStarted = performance.now()
    evidence.parser = { name: 'Bun.Transpiler', version: globalThis.Bun?.version || null }
    const pinned = afterFiles.get('scenarios/.bun-version')?.source.trim()
    if (pinned && (globalThis.Bun?.version !== pinned || beforeFiles.get('scenarios/.bun-version')?.source.trim() !== pinned)) return full('pinned-parser-version-drift')
    evidence.nativeFiles = [...afterFiles.keys()].filter(nativeTest).sort(); evidence.nativeInventoryDigest = digest(evidence.nativeFiles)
    evidence.beforeGraphDigest = before.digest; evidence.afterGraphDigest = after.digest
    evidence.rootInputsDigest = digest([before.inputs, after.inputs])
    evidence.unknowns = [...new Map([...before.unknowns, ...after.unknowns].map((entry) => [JSON.stringify(entry), entry])).values()]
    const visited = new Set(paths); const queue = [...paths]
    for (let i = 0; i < queue.length; i++) for (const reverse of [before.reverse, after.reverse]) for (const consumer of reverse.get(queue[i]) || []) if (!visited.has(consumer)) { visited.add(consumer); queue.push(consumer) }
    // 任一未知边可能指向本轮变更；其所有原生测试消费者都强制执行，而不是忽略缺口。
    const mandatory = new Set(evidence.unknowns.map(({ file }) => file).filter(Boolean)); const unknownQueue = [...mandatory]
    for (let i = 0; i < unknownQueue.length; i++) for (const reverse of [before.reverse, after.reverse]) for (const consumer of reverse.get(unknownQueue[i]) || []) if (!mandatory.has(consumer)) { mandatory.add(consumer); unknownQueue.push(consumer) }
    if (evidence.unknowns.some(({ reason }) => reason.includes('pinned-bun-parser'))) return full('pinned-bun-parser-unavailable')
    const unknownSources = [...new Set(evidence.unknowns.map(({ file }) => file).filter(Boolean))].sort()
    evidence.unknownSourceCount = unknownSources.length
    evidence.unknownConsumers = Object.fromEntries(unknownSources.map((source) => {
      const consumers = new Set([source]), queue = [source]
      for (let i = 0; i < queue.length; i++) for (const reverse of [before.reverse, after.reverse]) for (const consumer of reverse.get(queue[i]) || []) if (!consumers.has(consumer)) { consumers.add(consumer); queue.push(consumer) }
      return [source, [...consumers].filter((file) => nativeTest(file) && afterFiles.has(file)).map((file) => evidence.nativeFiles.indexOf(file)).sort((a,b) => a-b)]
    }))
    evidence.mandatoryNativeIndexes = [...mandatory].filter((file) => nativeTest(file) && afterFiles.has(file)).map((file) => evidence.nativeFiles.indexOf(file)).sort((a,b) => a-b)
    const files = [...new Set([...visited, ...mandatory])].filter((file) => nativeTest(file) && afterFiles.has(file)).sort()
    for (const { status, paths } of changes) if (/^[AM]/.test(status)) for (const file of paths) if (nativeTest(file) && afterFiles.has(file) && !files.includes(file)) files.push(file)
    evidence.reason = 'dual-static-closure-with-mandatory-unknown-consumers'; evidence.affectedModules = [...visited].sort(); evidence.selectedFilesDigest = digest(files.sort())
    metrics.closureMs = performance.now() - closureStarted; metrics.totalMs = performance.now() - started
    return { files: files.sort(), evidence, metrics }
  } catch (error) { evidence.unknowns.push({ reason: error.message }); return full('static-module-evidence-unavailable') }
}
