import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { parseArgs } from 'node:util'

import { checkIconImport } from './check-import.mjs'
import { analyzeReactIcons, isIconToolSource, isReactIconEntry } from './react-icons.mjs'
import { captureSnapshot, contentHash, reportMetadata } from './snapshot.mjs'
import { inventoryAssets } from './usage-assets.mjs'
import {
  indexBindings,
  isIdentifierUse,
  literal,
  nodeName,
  parseSource,
  visitTree,
} from './usage-ast.mjs'
import { iconResource, iconTarget, moduleResolver } from './usage-resolve.mjs'
import { attributeValue, createStyleReader, indexModule, styleFindings } from './usage-styles.mjs'

const rootDirectory = fileURLToPath(new URL('../../../', import.meta.url))
const toolVersion = '2.0.0'
const toolFiles = [
  'check-import.mjs',
  'react-icons.mjs',
  'scan-usage.mjs',
  'snapshot.mjs',
  'usage-ast.mjs',
  'usage-assets.mjs',
  'usage-resolve.mjs',
  'usage-styles.mjs',
]
const sourceFile = /\.[cm]?[jt]sx?$/
const scanScope = /^(?:frontend|packages|contracts)\//
const hostFile = /^frontend\/([^/]+)\//
const testFile = /\.(?:spec|test|e2e)\.[cm]?[jt]sx?$|\/__tests__\//
const galleryFile = /^frontend\/icons\/app\//
const scopeSkips = /\/lib\/graphql\/generated\/|\.(?:d\.ts|d\.mts|d\.cts)$|\/node_modules\//
const styleFile = /\.(?:css|scss)$/

function isSource(file) {
  return scanScope.test(file) && !scopeSkips.test(file) && sourceFile.test(file)
}

function isReportInput(file) {
  // These tools produce reports, sources or build observations. Runtime references
  // are audited in their consumers. The relevant scan rule bytes are hashed separately.
  if (file.startsWith('frontend/icons/scripts/')) return false
  return (
    (scanScope.test(file) &&
      !scopeSkips.test(file) &&
      (sourceFile.test(file) ||
        styleFile.test(file) ||
        /\.(?:svg|json|yaml|txt|png)$/.test(file) ||
        /(?:^|\/)(?:LICENSE|NOTICE)(?:\.|$)/.test(file))) ||
    ['package.json', 'pnpm-lock.yaml', 'pnpm-workspace.yaml'].includes(file)
  )
}

export function usageReportMetadata(snapshot) {
  return reportMetadata(snapshot, {
    toolVersion,
    inputPaths: isReportInput,
    extraInputs: toolFiles.map((file) => contentHash(readFileSync(new URL(file, import.meta.url)))),
  })
}

function lookupHost(file) {
  if (galleryFile.test(file)) return 'icon-gallery'
  return file.match(hostFile)?.[1] ?? 'shared'
}

function locator(file, node) {
  return {
    file,
    line: node.loc.start.line,
    column: node.loc.start.column + 1,
    host: lookupHost(file),
  }
}

function exportedFile(modules, resolve, file, member, seen = new Set()) {
  const key = `${file}#${member}`
  if (seen.has(key)) return undefined
  const from = modules.get(file)?.exports.get(member)
  if (!from) return file
  const target = resolve(file, from.moduleName)
  if (!target) return file
  seen.add(key)
  return exportedFile(modules, resolve, target, from.member, seen)
}

function moduleTarget(modules, resolve, file, specifier, member, trace = new Set(), depth = 0) {
  if (depth >= 30) return undefined
  const resolved = resolve(file, specifier)
  const direct = iconTarget(specifier, resolved, member)
  if (direct && !direct.resolved) return direct
  const index = modules.get(resolved)
  if (!index) return direct
  const key = `${resolved}#${member}`
  if (trace.has(key)) return direct
  const next = new Set(trace).add(key)
  const from = index.exports.get(member)
  if (from) {
    if (direct)
      return { ...direct, resolved: exportedFile(modules, resolve, resolved, member) ?? resolved }
    return moduleTarget(modules, resolve, resolved, from.moduleName, from.member, next, depth + 1)
  }
  if (member === 'default') return direct
  for (const star of index.stars) {
    const result = moduleTarget(modules, resolve, resolved, star, member, next, depth + 1)
    if (result) return result
  }
  return direct
}

function markerWorkflow(file) {
  return /^frontend\/core\/(?:render\/MarkerRender\/|ui\/MarkerPicker\/)/.test(file)
}

function normalizeCallUse(parent, key) {
  if (!parent) return 'value'
  if (parent.type === 'JSXOpeningElement' || parent.type === 'JSXMemberExpression') return 'jsx'
  if (parent.type === 'ObjectProperty' && key === 'value') return 'configuration'
  if (parent.type === 'ConditionalExpression') return 'conditional'
  if (parent.type.startsWith('Export')) return 'reexport'
  return 'value'
}

export function scanModule(file, code, context = {}) {
  const { modules = new Map(), resolve = () => undefined, read = () => undefined } = context
  const program = parseSource(code, file)
  const scopes = indexBindings(program)
  const style = context.style ?? createStyleReader(resolve, read)
  const references = []
  const violations = []
  const unresolved = []
  const add = (node, target, use, detail) =>
    references.push({
      ...locator(file, node),
      ...target,
      use,
      ...detail,
    })
  const flag = (node, rule, detail) =>
    violations.push({
      ...locator(file, node),
      rule,
      detail,
    })
  const enforceReactImports = !isIconToolSource(file)
  const reactMembers = new WeakMap()
  if (enforceReactImports) {
    const analysis = analyzeReactIcons(program)
    for (const { node, rule, detail } of analysis.violations) flag(node, rule, detail)
    for (const { source, members } of analysis.imports) {
      for (const [name, references] of members) {
        for (const reference of references) reactMembers.set(reference, { source, name })
      }
    }
  }
  const unknown = (node, reason, detail) =>
    unresolved.push({
      ...locator(file, node),
      reason,
      detail: detail?.slice(0, 350),
    })
  const ignoredClosingTag = (node) => {
    let parent = node
    while (parent?.type === 'JSXMemberExpression') parent = scopes.parent(parent)
    return parent?.type === 'JSXClosingElement'
  }
  const referenceTarget = (binding, member = binding?.member) =>
    binding?.moduleName
      ? moduleTarget(modules, resolve, file, binding.moduleName, member)
      : undefined

  function inspectImport(node, specifier, member, use) {
    const resolved = resolve(file, specifier)
    const target = moduleTarget(modules, resolve, file, specifier, member)
    const rule = checkIconImport(file, specifier, resolved, target, use)
    if (
      rule &&
      !(
        enforceReactImports &&
        isReactIconEntry(specifier) &&
        ['ExportNamedDeclaration', 'ExportAllDeclaration', 'ImportExpression'].includes(node.type)
      )
    )
      flag(node, rule, specifier)
    if (target) {
      add(node, target, use, { importPath: specifier })
      if (target.namespace && use === 'reexport') flag(node, 'namespace-escape', specifier)
      if (target.legacy && !target.source.endsWith('.tsx') && !target.source.endsWith('.ts')) {
        unknown(node, 'unresolved-icon-import', specifier)
      }
    }
  }

  const isCanonicalEntry = (binding) =>
    enforceReactImports && /^@groupher\/icons\/(site|logos)$/.test(binding?.moduleName ?? '')
  const reactTarget = (reference) =>
    reference && moduleTarget(modules, resolve, file, reference.source, reference.name)

  visitTree(program, (node, parent, key) => {
    const reference = reactMembers.get(node)
    if (reference && node.type !== 'JSXMemberExpression' && node.type !== 'TSQualifiedName') {
      add(node, reactTarget(reference), normalizeCallUse(parent, key))
      return
    }
    if (node.type === 'ImportDeclaration') {
      if (
        node.importKind === 'type' ||
        (node.specifiers.length && node.specifiers.every(({ importKind }) => importKind === 'type'))
      ) {
        const specifier = node.source.value
        const resolved = resolve(file, specifier)
        const target = moduleTarget(modules, resolve, file, specifier, '*')
        const rule = checkIconImport(file, specifier, resolved, target, 'type-import')
        if (rule) flag(node, rule, specifier)
      }
      const specifiers = node.specifiers.filter((item) => item.importKind !== 'type')
      if (node.importKind !== 'type') {
        if (!node.specifiers.length) inspectImport(node, node.source.value, 'default', 'import')
        for (const item of specifiers)
          inspectImport(
            item,
            node.source.value,
            item.type === 'ImportNamespaceSpecifier' ? '*' : (nodeName(item.imported) ?? 'default'),
            'import',
          )
      }
      return
    }
    if (node.type === 'ExportAllDeclaration' || node.type === 'ExportNamedDeclaration') {
      if (!node.source || node.exportKind === 'type') return
      if (enforceReactImports && isReactIconEntry(node.source.value)) return
      const specifiers = node.specifiers?.filter((item) => item.exportKind !== 'type') ?? []
      if (!node.specifiers) inspectImport(node, node.source.value, '*', 'reexport')
      for (const item of specifiers) {
        inspectImport(item, node.source.value, nodeName(item.local) ?? '*', 'reexport')
      }
      return
    }
    const dynamicImport =
      node.type === 'ImportExpression' ||
      (node.type === 'CallExpression' && node.callee.type === 'Import')
    if (dynamicImport) {
      const source = node.source ?? node.arguments[0]
      const specifier = literal(source)
      if (typeof specifier === 'string') inspectImport(node, specifier, '*', 'dynamic')
      else {
        const expression = code.slice(source.start, source.end)
        if (/(?:icon|glyph|svg|logo|provider)/i.test(expression))
          unknown(node, 'dynamic-import', expression)
        if (/@groupher\/icons/.test(expression)) flag(node, 'icon-entry-indirection', expression)
      }
      return
    }
    if (
      node.type === 'CallExpression' &&
      node.callee.type === 'MemberExpression' &&
      /^(?:vi|jest)$/.test(nodeName(node.callee.object)) &&
      /^(?:mock|doMock|unmock|doUnmock|importActual)$/.test(nodeName(node.callee.property))
    ) {
      const source = literal(node.arguments[0])
      if (typeof source === 'string') inspectImport(node, source, 'default', 'test-mock')
      return
    }
    if (
      node.type === 'TSImportEqualsDeclaration' &&
      node.moduleReference.type === 'TSExternalModuleReference'
    ) {
      const source = literal(node.moduleReference.expression)
      if (typeof source === 'string') inspectImport(node, source, '*', 'require')
      return
    }
    if (
      node.type === 'CallExpression' &&
      node.callee.type === 'Identifier' &&
      node.callee.name === 'require'
    ) {
      const source = literal(node.arguments[0])
      if (typeof source === 'string') inspectImport(node, source, '*', 'require')
      return
    }
    if (node.type === 'CallExpression' && node.callee.type === 'Identifier') {
      const imported = scopes.lookup(node.callee, node.callee.name)
      const from = imported?.moduleName
      const resolved = from ? resolve(file, from) : undefined
      if (
        from === '@groupher/icons/iconhub' ||
        from === '~/ui/IconHub/sprite' ||
        from === '~/utils/icons' ||
        /\/(?:IconHub\/sprite|iconhub\/paths)\.ts$/.test(resolved ?? '')
      ) {
        const member = imported.member
        const provider = literal(node.arguments[0])
        const name = literal(node.arguments[1])
        if (['getIconFilePath', 'getIconSpriteHref'].includes(member)) {
          if (typeof provider === 'string' && typeof name === 'string') {
            const source =
              member === 'getIconSpriteHref'
                ? `/icons/${provider}.sprite.svg#${provider}-${name}`
                : `/icons/${provider}/${name}.svg`
            add(node, { classification: 'selectable', source, provider, name }, 'path-call')
          } else {
            unknown(node, 'dynamic-iconhub-path', code.slice(node.start, node.end))
          }
        } else if (member === 'getDevLogoFilePath') {
          if (typeof provider === 'string') {
            add(
              node,
              {
                classification: 'selectable',
                source: `/icons/devicon/${provider}-original.svg`,
                provider: 'dev',
                name: provider,
              },
              'path-call',
            )
          } else {
            unknown(node, 'dynamic-devicon-path', code.slice(node.start, node.end))
          }
        }
      }
      return
    }
    if (
      node.type === 'CallExpression' &&
      node.callee.type === 'MemberExpression' &&
      node.callee.object?.type === 'MetaProperty' &&
      /^glob(?:Eager)?$/.test(nodeName(node.callee.property))
    ) {
      const pattern = code.slice(node.arguments[0]?.start, node.arguments[0]?.end)
      if (/(?:icon|glyph|svg|logo|provider)/i.test(pattern)) unknown(node, 'glob-import', pattern)
      if (
        /@groupher\/icons|\/icons\/(?:logos|site|artwork|landing)/.test(pattern) &&
        !file.startsWith('frontend/icons/') &&
        !(testFile.test(file) && /\/logos\/\*/.test(pattern))
      ) {
        flag(node, 'icon-entry-indirection', pattern)
      }
      return
    }
    if (node.type === 'JSXOpeningElement') {
      const { name } = node
      const binding =
        name.type === 'JSXIdentifier'
          ? scopes.lookup(name, name.name)
          : name.object?.type === 'JSXIdentifier'
            ? scopes.lookup(name.object, name.object.name)
            : undefined
      const canonical = reactTarget(reactMembers.get(name))
      const target = canonical ?? (isCanonicalEntry(binding) ? undefined : referenceTarget(binding))
      if (!target) return
      const styles = style(file, code, node, scopes)
      let useTitle =
        attributeValue(node, scopes, 'aria-label') ?? attributeValue(node, scopes, 'title')
      let wrapper
      for (let ancestor = scopes.parent(node); ancestor; ancestor = scopes.parent(ancestor)) {
        const opening = ancestor.openingElement
        if (!opening || opening === node) continue
        useTitle ??=
          attributeValue(opening, scopes, 'aria-label') ?? attributeValue(opening, scopes, 'title')
        if (
          nodeName(opening.name) === 'button' ||
          nodeName(opening.name) === 'a' ||
          /Button|Link$/.test(nodeName(opening.name) ?? '')
        ) {
          wrapper = style(file, code, opening, scopes)
          break
        }
      }
      const details = {
        ...styles,
        ...(useTitle ? { useTitle } : {}),
        ...(wrapper?.styleRisks.length
          ? { wrapperStyleRisks: wrapper.styleRisks, wrapperStyleSources: wrapper.styleSources }
          : {}),
      }
      if (target.hub) {
        const provider = attributeValue(node, scopes, 'provider')
        const icon = attributeValue(node, scopes, 'icon')
        const selected = markerWorkflow(file)
        if (!selected && typeof provider === 'string' && typeof icon === 'string') {
          add(
            name,
            { ...target, classification: 'system', provider, name: icon },
            'iconhub-jsx',
            details,
          )
          flag(name, 'system-iconhub', `${provider}/${icon}`)
        } else {
          add(
            name,
            {
              ...target,
              classification: selected ? 'selectable' : 'review',
              provider,
              name: icon ?? target.name,
            },
            'iconhub-jsx',
            details,
          )
          unknown(
            node,
            selected ? 'persisted-iconhub' : 'dynamic-iconhub',
            code.slice(node.start, node.end),
          )
        }
        if (attributeValue(node, scopes, 'mode') !== 'sprite') styles.styleRisks.push('mask')
      } else if (target.namespace && name.type === 'JSXMemberExpression') {
        const member = nodeName(name.property)
        add(name, referenceTarget(binding, member) ?? { ...target, name: member }, 'jsx', details)
      } else if (!target.namespace) {
        add(name, target, 'jsx', details)
      }
      return
    }
    if (node.type === 'StringLiteral') {
      const resource = iconResource(node.value)
      if (resource) add(node, resource, 'resource')
      return
    }
    if (node.type === 'TemplateLiteral') {
      const source = code.slice(node.start, node.end)
      const resource = iconResource(literal(node))
      if (resource) add(node, resource, 'resource')
      if (!resource && /\/icons\//.test(source) && /\.svg|\.sprite/.test(source))
        unknown(node, 'dynamic-resource', source)
      return
    }
    if (!isIdentifierUse(node, parent, key) || ignoredClosingTag(parent)) return
    const binding = scopes.lookup(node, node.name)
    if (isCanonicalEntry(binding)) return
    const target = referenceTarget(binding)
    if (!target) return
    const memberAccess =
      ['MemberExpression', 'OptionalMemberExpression', 'JSXMemberExpression'].includes(
        parent.type,
      ) && key === 'object'
    if (target.namespace) {
      if (memberAccess && !parent.computed) {
        if (parent.type !== 'JSXMemberExpression') {
          const member = nodeName(parent.property)
          const owner = scopes.parent(parent)
          add(
            parent,
            referenceTarget(binding, member) ?? { ...target, name: member },
            normalizeCallUse(owner, owner?.value === parent ? 'value' : undefined),
          )
        }
      } else {
        const rule = memberAccess ? 'namespace-computed-access' : 'namespace-escape'
        if (galleryFile.test(file)) {
          unknown(node, 'gallery-dynamic-access', binding.moduleName)
        } else {
          flag(node, rule, code.slice(parent.start, parent.end).slice(0, 300))
          unknown(node, rule, binding.moduleName)
        }
      }
      return
    }
    if (parent.type !== 'JSXOpeningElement' && parent.type !== 'JSXMemberExpression') {
      add(node, target, normalizeCallUse(parent, key))
    }
  })
  return { references, unresolved, violations }
}

function reachableHosts(modules, resolve) {
  const reachability = new Map()
  const actualHosts = new Set()
  for (const [file] of modules) {
    const host = lookupHost(file)
    if (['shared', 'core', 'icons', 'e2e', 'mock-server'].includes(host) || testFile.test(file))
      continue
    if (/\/(?:src|app|routes)\//.test(file)) actualHosts.add(host)
  }
  for (const host of [...actualHosts].sort()) {
    const queue = [...modules.keys()].filter(
      (file) => lookupHost(file) === host && !testFile.test(file),
    )
    for (let i = 0; i < queue.length; i++) {
      const file = queue[i]
      if (!reachability.has(file)) reachability.set(file, new Set())
      const consumers = reachability.get(file)
      if (consumers.has(host)) continue
      consumers.add(host)
      for (const edge of modules.get(file)?.edges ?? []) {
        const resolved = resolve(file, edge)
        if (resolved) queue.push(resolved)
      }
    }
  }
  return reachability
}

export function scanUsage(root, snapshot = captureSnapshot(root)) {
  const resolve = moduleResolver(root, snapshot.files)
  const modules = new Map()
  const code = new Map()
  const references = []
  const violations = []
  const unresolved = []
  const cssRisks = []
  const read = (file) =>
    code.get(file) ??
    (existsSync(path.join(root, file)) ? readFileSync(path.join(root, file), 'utf8') : undefined)

  for (const [file] of snapshot.files) {
    if (!isReportInput(file)) continue
    if (styleFile.test(file)) {
      const lines = read(file).split(/\r?\n/)
      for (const [index, line] of lines.entries()) {
        for (const match of line.matchAll(
          /url\(\s*['"]?([^'")\s]+\.svg(?:#[^'")\s]+)?)['"]?\s*\)/g,
        )) {
          const target =
            iconResource(match[1]) ??
            (resolve(file, match[1]) && iconTarget(match[1], resolve(file, match[1])))
          if (target)
            references.push({
              file,
              line: index + 1,
              column: match.index + 1,
              host: lookupHost(file),
              ...target,
              use: 'stylesheet-resource',
              styleRisks: styleFindings(line),
            })
        }
        if (/mask-image|mask-position|mask-size|\.bg-current|\bsvg\s*[{>,]/i.test(line)) {
          cssRisks.push({
            file,
            line: index + 1,
            source: line.trim().slice(0, 350),
            risks: styleFindings(line),
          })
        }
      }
    }
    if (!isSource(file)) continue
    try {
      const text = read(file)
      modules.set(file, indexModule(parseSource(text, file)))
      if (/\b(?:import|export)\b|\.sprite\.svg|\/icons\//.test(text)) code.set(file, text)
    } catch (error) {
      unresolved.push({ file, reason: 'parse-error', detail: error.message })
    }
  }
  const reachability = reachableHosts(modules, resolve)
  const style = createStyleReader(resolve, read)
  for (const [file, text] of code) {
    const result = scanModule(file, text, { resolve, read, modules, style })
    references.push(...result.references)
    unresolved.push(...result.unresolved)
    violations.push(...result.violations)
  }
  for (const reference of references) {
    reference.consumers = [...(reachability.get(reference.file) ?? [])]
    if (testFile.test(reference.file)) reference.test = true
  }
  const styleRisks = references
    .filter(({ styleRisks }) => styleRisks?.length)
    .map(({ file, line, name, provider, styleRisks, styleSources }) => ({
      file,
      line,
      name,
      provider,
      styleRisks,
      styleSources,
    }))
  const hosts = {}
  for (const reference of references) {
    if (reference.test) continue
    for (const host of reference.consumers) {
      hosts[host] ??= { sources: new Set(), direct: 0, shared: 0 }
      hosts[host].sources.add(reference.file)
      if (reference.host === host) hosts[host].direct++
      else hosts[host].shared++
    }
  }
  for (const host of Object.values(hosts)) host.sources = [...host.sources].sort()
  return {
    ...usageReportMetadata(snapshot),
    ...inventoryAssets(root, snapshot.files, references),
    references,
    duplicatesByNameAreCandidates: true,
    styleRisks,
    cssRisks,
    unresolved,
    violations,
    hosts,
  }
}

function readFrozenSnapshot(filename) {
  const parsed = JSON.parse(readFileSync(filename, 'utf8'))
  return {
    ...parsed,
    files: new Map(Array.isArray(parsed.files) ? parsed.files : Object.entries(parsed.files)),
    deleted: new Set(parsed.deleted),
  }
}

function verifyFrozenInputs(root, snapshot) {
  for (const [file, verifiedHash] of snapshot.files) {
    if (!isReportInput(file)) continue
    const archived = path.join(root, file)
    if (!existsSync(archived) || contentHash(readFileSync(archived)) !== verifiedHash) {
      throw new Error(`Frozen usage input missing or changed: ${file}`)
    }
  }
}

function main() {
  const { values } = parseArgs({
    options: {
      out: { type: 'string' },
      check: { type: 'string' },
      strict: { type: 'boolean' },
      'baseline-snapshot': { type: 'string' },
      'baseline-source': { type: 'string' },
    },
  })
  if (Boolean(values['baseline-snapshot']) !== Boolean(values['baseline-source'])) {
    throw new Error('--baseline-snapshot and --baseline-source must be passed together')
  }
  if (values.check) {
    const actual = JSON.parse(readFileSync(values.check, 'utf8'))
    const input = usageReportMetadata(captureSnapshot(rootDirectory))
    if (actual.schemaVersion !== input.schemaVersion || actual.inputHash !== input.inputHash) {
      console.error(
        'Icon usage report is stale or has an unsupported schema. Run scan-usage.mjs again.',
      )
      process.exitCode = 1
      return
    }
    console.log(`Icon usage report inputs match ${input.inputHash}`)
    return
  }
  const snapshot = values['baseline-snapshot']
    ? readFrozenSnapshot(values['baseline-snapshot'])
    : captureSnapshot(rootDirectory)
  const root = values['baseline-source'] ? path.resolve(values['baseline-source']) : rootDirectory
  if (values['baseline-source']) verifyFrozenInputs(root, snapshot)
  const report = scanUsage(root, snapshot)
  if (values.out) {
    const filename = path.resolve(values.out)
    mkdirSync(path.dirname(filename), { recursive: true })
    const staged = `${filename}.${process.pid}.tmp`
    writeFileSync(staged, JSON.stringify(report, null, 2) + '\n', { flag: 'wx' })
    renameSync(staged, filename)
  } else if (!values.strict) {
    process.stdout.write(JSON.stringify(report, null, 2) + '\n')
  }
  if (!values.strict) return
  const failures = [
    ...report.violations,
    ...report.unresolved.filter(({ reason }) => reason === 'parse-error'),
  ]
  for (const { file, line, column, rule, reason, detail } of failures) {
    console.error(`${file}:${line ?? 1}:${column ?? 1}: ${rule ?? reason}: ${detail}`)
  }
  console.log(
    `Icon import audit: ${failures.length} violations, ${report.references.length} references`,
  )
  if (failures.length) process.exitCode = 1
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) main()
