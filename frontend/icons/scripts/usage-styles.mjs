import { indexBindings, literal, nodeName, parseSource, visitTree } from './usage-ast.mjs'

const checks = [
  ['mask', /\b(?:bg-current|mask(?:Image|-image|-size|-repeat|-position)?|webkitMaskImage)\b/i],
  ['background', /\bbg-[\w[]|\bbackground(?:Color|-color)?\b/],
  ['color', /\b(?:currentColor|text-(?:digest|title|link|hint|rainbow|[a-z]+-\d+))\b/],
  ['fill', /\bfill(?:[\s='":]|-[\w[])/],
  ['stroke', /\bstroke(?:[\s='":]|-[\w[])/],
  ['size', /(?:\b(?:size|w|h|min-w|max-w|min-h|max-h)-|\b(?:width|height)\b)/],
  ['rotation', /\b(?:rotate-|transform(?:=|:)|origin-)/],
  [
    'interaction',
    /\b(?:hover:|group-hover:|focus:|focus-visible:|disabled:|group-data-\[|aria-selected:|data-\[state)/,
  ],
]

export function styleFindings(text) {
  return checks.filter(([, pattern]) => pattern.test(text)).map(([label]) => label)
}

export function createStyleReader(resolve, read) {
  const propertyCache = new Map()

  function propertyStyles(file, member) {
    if (!propertyCache.has(file)) {
      const source = read(file)
      if (!source) return []
      const properties = new Map()
      visitTree(parseSource(source, file), (node) => {
        if (node.type !== 'ObjectProperty' || node.computed) return
        const key = nodeName(node.key)
        if (key === undefined) return
        const exact = source.slice(node.value.start, node.value.end)
        if (!properties.has(key)) properties.set(key, [])
        properties.get(key).push(exact)
      })
      propertyCache.set(file, properties)
    }
    return propertyCache.get(file).get(member) ?? []
  }

  return function attributeStyles(file, source, opening, scopes) {
    const risks = new Set()
    const styles = []
    for (const attribute of opening.attributes) {
      const key = nodeName(attribute.name)
      if (attribute.type === 'JSXSpreadAttribute') {
        risks.add('style-needs-review')
        continue
      }
      if (
        ![
          'className',
          'style',
          'width',
          'height',
          'fill',
          'stroke',
          'size',
          'color',
          'mode',
        ].includes(key)
      )
        continue
      const raw = source.slice(attribute.start, attribute.end)
      for (const risk of styleFindings(raw)) risks.add(risk)
      const value = attribute.value?.expression ?? attribute.value
      if (key === 'mode' && literal(value) === 'mask') risks.add('mask')
      if (['className', 'style'].includes(key) && value && literal(value) === undefined) {
        let found = false
        visitTree(value, (piece) => {
          if (
            piece.type !== 'MemberExpression' ||
            piece.computed ||
            piece.object.type !== 'Identifier'
          )
            return
          const salonCall = scopes.lookup(piece.object, piece.object.name)?.expression
          if (salonCall?.type !== 'CallExpression' || salonCall.callee.type !== 'Identifier') return
          const { moduleName } = scopes.lookup(salonCall.callee, salonCall.callee.name) ?? {}
          if (!moduleName || !/(?:salon|styles)(?:$|\/)/.test(moduleName)) return
          const salonFile = resolve(file, moduleName)
          const member = nodeName(piece.property)
          if (!salonFile) return
          for (const exact of propertyStyles(salonFile, member)) {
            for (const risk of styleFindings(exact)) risks.add(risk)
            styles.push({ file: salonFile, property: member, source: exact.slice(0, 350) })
            found = true
          }
        })
        if (!found && !/['"`]/.test(raw)) risks.add('style-needs-review')
      }
    }
    return { styleRisks: [...risks], styleSources: styles }
  }
}

export function attributeValue(opening, scopes, key, seen = new Set()) {
  const attribute = opening.attributes.find(({ name }) => nodeName(name) === key)
  const value = attribute?.value?.expression ?? attribute?.value
  function unwrap(node) {
    if (node?.type !== 'Identifier') return literal(node)
    if (seen.has(node)) return undefined
    seen.add(node)
    return unwrap(scopes.lookup(node, node.name)?.expression)
  }
  return unwrap(value)
}

export function indexModule(program) {
  const scopes = indexBindings(program)
  const edges = new Set()
  const exports = new Map()
  const stars = []
  for (const statement of program.body) {
    if (
      statement.source?.value &&
      statement.importKind !== 'type' &&
      statement.exportKind !== 'type'
    ) {
      edges.add(statement.source.value)
    }
    if (statement.type === 'ExportAllDeclaration' && statement.exportKind !== 'type') {
      stars.push(statement.source.value)
    }
    if (statement.type === 'ExportNamedDeclaration' && statement.exportKind !== 'type') {
      for (const specifier of statement.specifiers) {
        if (specifier.exportKind === 'type') continue
        const from = statement.source
          ? { moduleName: statement.source.value, member: nodeName(specifier.local) ?? '*' }
          : scopes.lookup(specifier.local, nodeName(specifier.local))
        if (from?.moduleName) exports.set(nodeName(specifier.exported), from)
        if (from?.expression?.type === 'Identifier') {
          const indirectlyImported = scopes.lookup(from.expression, from.expression.name)
          if (indirectlyImported?.moduleName)
            exports.set(nodeName(specifier.exported), indirectlyImported)
        }
      }
    }
    if (
      statement.type === 'ExportDefaultDeclaration' &&
      statement.declaration.type === 'Identifier'
    ) {
      const from = scopes.lookup(statement.declaration, statement.declaration.name)
      if (from?.moduleName) exports.set('default', from)
    }
    if (
      statement.type === 'ExportNamedDeclaration' &&
      statement.declaration?.type === 'VariableDeclaration'
    ) {
      for (const declaration of statement.declaration.declarations) {
        if (declaration.init?.type !== 'Identifier' || declaration.id.type !== 'Identifier')
          continue
        const from = scopes.lookup(declaration.init, declaration.init.name)
        if (from?.moduleName) exports.set(declaration.id.name, from)
      }
    }
  }
  visitTree(program, (node) => {
    if (node.type === 'ImportExpression' && literal(node.source)) edges.add(literal(node.source))
    if (
      node.type === 'CallExpression' &&
      node.callee.type === 'Import' &&
      literal(node.arguments[0])
    ) {
      edges.add(literal(node.arguments[0]))
    }
  })
  return { edges, exports, stars }
}
