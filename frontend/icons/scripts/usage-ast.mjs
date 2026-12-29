import { parse } from '@babel/parser'

export function parseSource(code, file) {
  return parse(code, {
    sourceType: 'unambiguous',
    plugins: [
      ...(/\.[cm]?tsx?$/.test(file) ? ['typescript'] : []),
      ...(/\.(?:[cm]?js|jsx|tsx)$/.test(file) ? ['jsx'] : []),
      'decorators-legacy',
    ],
  }).program
}

const metadata = new Set([
  'loc',
  'start',
  'end',
  'leadingComments',
  'trailingComments',
  'innerComments',
  'extra',
])
export function visitTree(node, visitor, parent, key) {
  if (!node?.type) return
  visitor(node, parent, key)
  for (const [field, value] of Object.entries(node)) {
    if (metadata.has(field)) continue
    if (Array.isArray(value)) {
      for (const child of value) visitTree(child, visitor, node, field)
    } else {
      visitTree(value, visitor, node, field)
    }
  }
}

function patternNames(pattern) {
  switch (pattern?.type) {
    case 'Identifier':
      return [pattern.name]
    case 'RestElement':
      return patternNames(pattern.argument)
    case 'AssignmentPattern':
      return patternNames(pattern.left)
    case 'ObjectPattern':
      return pattern.properties.flatMap((property) =>
        patternNames(property.type === 'RestElement' ? property.argument : property.value),
      )
    case 'ArrayPattern':
      return pattern.elements.flatMap(patternNames)
    case 'TSParameterProperty':
      return patternNames(pattern.parameter)
    default:
      return []
  }
}

const functionNodes = new Set([
  'ArrowFunctionExpression',
  'FunctionDeclaration',
  'FunctionExpression',
  'ObjectMethod',
  'ClassMethod',
  'ClassPrivateMethod',
])
const lexicalNodes = new Set([
  'BlockStatement',
  'StaticBlock',
  'CatchClause',
  'ClassExpression',
  'ForStatement',
  'ForInStatement',
  'ForOfStatement',
  'SwitchStatement',
  'TSModuleBlock',
])

/** Track value bindings separately from type declarations, including pre-declaration shadowing. */
export function indexBindings(program) {
  const scopes = new WeakMap()
  const parentNodes = new WeakMap()
  visitTree(program, (node, parent) => {
    const enclosing = scopes.get(parent)
    const isFunction = functionNodes.has(node.type)
    const startsScope = !enclosing || isFunction || lexicalNodes.has(node.type)
    const scope = startsScope
      ? { parent: enclosing, isFunction: !enclosing || isFunction, bindings: new Map() }
      : enclosing
    scopes.set(node, scope)
    parentNodes.set(node, parent)

    function declare(pattern, value, target = scope) {
      for (const name of patternNames(pattern)) target.bindings.set(name, value)
    }

    if (isFunction) {
      for (const param of node.params) declare(param, null)
      if (node.type === 'FunctionExpression') declare(node.id, null)
    }
    if (node.type === 'CatchClause') declare(node.param, null)
    if (node.type === 'ClassExpression') declare(node.id, null)
    if (
      [
        'ClassDeclaration',
        'FunctionDeclaration',
        'TSEnumDeclaration',
        'TSModuleDeclaration',
      ].includes(node.type)
    ) {
      declare(node.id, null, enclosing)
    }
    if (node.type === 'ImportDeclaration' && node.importKind !== 'type') {
      for (const specifier of node.specifiers) {
        if (specifier.importKind === 'type') continue
        declare(specifier.local, {
          moduleName: node.source.value,
          member:
            specifier.type === 'ImportNamespaceSpecifier'
              ? '*'
              : (specifier.imported?.name ?? specifier.imported?.value ?? 'default'),
        })
      }
    }
    if (node.type === 'VariableDeclaration') {
      let target = scope
      if (node.kind === 'var') while (!target.isFunction) target = target.parent
      for (const declaration of node.declarations) {
        const value =
          node.kind === 'const' && declaration.id.type === 'Identifier'
            ? { expression: declaration.init }
            : null
        declare(declaration.id, value, target)
      }
    }
  })
  function lookup(node, name) {
    for (let scope = scopes.get(node); scope; scope = scope.parent) {
      if (scope.bindings.has(name)) return scope.bindings.get(name)
    }
    return null
  }
  return { lookup, parent: (node) => parentNodes.get(node) }
}

export function literal(node) {
  if (['StringLiteral', 'NumericLiteral', 'BooleanLiteral'].includes(node?.type)) return node.value
  if (node?.type === 'TemplateLiteral' && !node.expressions.length)
    return node.quasis[0].value.cooked
  return undefined
}

export function nodeName(node) {
  return node?.name ?? literal(node)
}

export function isIdentifierUse(node, parent, key) {
  if (node.type !== 'Identifier' && node.type !== 'JSXIdentifier') return false
  if (!parent || parent.type.startsWith('Import')) return false
  if (key === 'key' && !parent.computed) return false
  if (key === 'id' || key === 'label' || key === 'params') return false
  if (parent.type === 'JSXAttribute' && key === 'name') return false
  if (parent.type === 'JSXClosingElement' || parent.type === 'ObjectPattern') return false
  if (parent.type === 'ExportSpecifier' && key === 'exported') return false
  if (
    ['MemberExpression', 'OptionalMemberExpression', 'JSXMemberExpression'].includes(parent.type) &&
    key === 'property' &&
    !parent.computed
  )
    return false
  if (
    parent.type.startsWith('TS') &&
    [
      'TSPropertySignature',
      'TSMethodSignature',
      'TSImportType',
      'TSTypeParameter',
      'TSNamedTupleMember',
    ].includes(parent.type)
  )
    return false
  return true
}
