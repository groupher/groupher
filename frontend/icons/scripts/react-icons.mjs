import traverse from '@babel/traverse'
import MagicString from 'magic-string'

import { parseSource } from './usage-ast.mjs'

const entries = new Map([
  ['@groupher/icons/site', 'Icon'],
  ['@groupher/icons/logos', 'Logo'],
])

export const nativeSiteSvg = /^@groupher\/icons\/svg\/site\/([A-Z][A-Za-z0-9]*)\.svg\?raw$/

const aggregateEntry = /^@groupher\/icons\/(?:site|logos)$/
const reactSubpath = /^(@groupher\/icons\/(?:site|logos))\/([A-Z][A-Za-z0-9]*)$/

export function isReactIconEntry(source) {
  return aggregateEntry.test(source) || reactSubpath.test(source)
}

export function isIconToolSource(file) {
  return /(?:^|\/)frontend\/icons\//.test(file)
}

function staticMember(reference) {
  const parent = reference.parentPath
  if (
    (parent.isMemberExpression() ||
      parent.isOptionalMemberExpression() ||
      parent.isJSXMemberExpression()) &&
    reference.key === 'object' &&
    !parent.node.computed &&
    !parent.node.optional
  ) {
    return [parent.node, parent.node.property.name]
  }
  if (parent.isTSQualifiedName() && reference.key === 'left' && parent.parentPath.isTSTypeQuery()) {
    return [parent.node, parent.node.right.name]
  }
}

export function analyzeReactIcons(program) {
  const imports = []
  const violations = []
  const names = new Set()
  const native = []
  const fail = (node, rule, detail) => violations.push({ node, rule, detail })
  traverse(
    { type: 'File', program },
    {
      'Identifier|JSXIdentifier'(identifier) {
        names.add(identifier.node.name)
      },
      'ExportNamedDeclaration|ExportAllDeclaration|ImportExpression|TSImportType'({ node }) {
        const source = node.source?.value
        if (isReactIconEntry(source)) fail(node, 'icon-entry-indirection', source)
      },
      ImportDeclaration(declaration) {
        const { node } = declaration
        const source = node.source.value
        if (nativeSiteSvg.test(source) && node.specifiers[0]?.type === 'ImportDefaultSpecifier') {
          native.push(node)
        }
        if (reactSubpath.test(source)) {
          fail(node, 'react-icon-subpath', source)
          return
        }
        if (!aggregateEntry.test(source)) return
        const [specifier] = node.specifiers
        const namespace = entries.get(source)
        if (
          node.specifiers.length !== 1 ||
          specifier.type !== 'ImportNamespaceSpecifier' ||
          specifier.local.name !== namespace
        ) {
          fail(node, 'react-icon-namespace-import', source)
          return
        }
        const binding = declaration.scope.getBinding(namespace)
        const members = new Map()
        for (const reference of binding.referencePaths) {
          const match = staticMember(reference)
          if (!match || !match[1]) {
            const rule = reference.parentPath.node.computed
              ? 'namespace-computed-access'
              : 'namespace-escape'
            fail(reference.node, rule, source)
            continue
          }
          const [member, name] = match
          if (!members.has(name)) members.set(name, [])
          members.get(name).push(member)
        }
        for (const assignment of binding.constantViolations) {
          fail(assignment.node, 'namespace-escape', source)
        }
        imports.push({ node, source, namespace, members })
      },
    },
  )
  return { imports, violations, names, native }
}

export function transformReactIcons(code, file, { emptySystemIcons = false } = {}) {
  if (isIconToolSource(file) || !code.includes('@groupher/icons/')) return null
  const { imports, violations, names, native } = analyzeReactIcons(parseSource(code, file))
  if (violations.length) {
    const { node, rule, detail } = violations[0]
    throw new Error(`${file}:${node.loc.start.line}:${node.loc.start.column + 1} ${rule} ${detail}`)
  }
  if (!imports.length && !(emptySystemIcons && native.length)) return null
  const edit = new MagicString(code)
  if (emptySystemIcons) {
    for (const node of native) {
      edit.overwrite(node.start, node.end, `const ${node.specifiers[0].local.name} = '';`)
    }
  }
  for (const { node, source, namespace, members } of imports) {
    const declarations = []
    for (const [name, references] of members) {
      const base = `Groupher${namespace}${name}`
      let local = base
      for (let suffix = 2; names.has(local); suffix++) local = base + suffix
      names.add(local)
      const isType = node.importKind === 'type'
      if (emptySystemIcons && namespace === 'Icon' && !isType) {
        declarations.push(`function ${local}() { return null }`)
      } else {
        declarations.push(
          `import ${isType ? 'type ' : ''}${local} from ${JSON.stringify(`${source}/${name}`)};`,
        )
      }
      for (const reference of references) edit.overwrite(reference.start, reference.end, local)
    }
    edit.overwrite(node.start, node.end, declarations.join('\n'))
  }
  return {
    code: edit.toString(),
    map: edit.generateMap({ source: file, includeContent: true, hires: true }),
  }
}
