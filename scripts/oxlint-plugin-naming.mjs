/**
 * Naming rules shared by every workspace package.
 *
 * `kind` is banned only when it appears as a word in a declared name. That
 * keeps `targetKind` and `KIND_LABEL` in scope while leaving identifiers such
 * as `fallbackIndex` alone. Imports and member reads (`.kind`) are references,
 * not definitions, so they are intentionally not visited.
 */

const KIND_MESSAGE =
  'Avoid category names containing "kind"; use "type" or a domain-specific "*Type".'
const GET_MESSAGE =
  'Avoid the "get_" prefix; name the read after the resource or use a present-tense verb.'

/** Split an identifier into lowercase words across camelCase, snake_case, and kebab-case. */
export const wordsOf = (name) =>
  name
    .replace(/([a-z0-9])([A-Z])/g, '$1 $2')
    .replace(/([A-Z]+)([A-Z][a-z])/g, '$1 $2')
    .split(/[^A-Za-z0-9]+/)
    .filter(Boolean)
    .map((word) => word.toLowerCase())

/** Return true when any word in the identifier is `kind`. */
export const isKindName = (name) => wordsOf(name).includes('kind')

/** Return true when the identifier starts with `get_`. */
export const isGetName = (name) => /^get_/.test(name)

const reportName = (context, node, name, predicate, message) => {
  if (!name || !predicate(name)) return

  context.report({ node, message })
}

const checkPattern = (context, node, predicate, message) => {
  if (!node) return

  switch (node.type) {
    case 'Identifier':
      reportName(context, node, node.name, predicate, message)
      break
    case 'ObjectPattern':
      for (const property of node.properties ?? []) {
        if (property.type === 'Property') {
          checkPattern(context, property.value, predicate, message)
        } else if (property.type === 'RestElement') {
          checkPattern(context, property.argument, predicate, message)
        }
      }
      break
    case 'ArrayPattern':
      for (const element of node.elements ?? []) {
        checkPattern(context, element, predicate, message)
      }
      break
    case 'AssignmentPattern':
      checkPattern(context, node.left, predicate, message)
      break
    case 'RestElement':
      checkPattern(context, node.argument, predicate, message)
      break
    case 'TSParameterProperty':
      checkPattern(context, node.parameter, predicate, message)
      break
  }
}

const checkKey = (context, key, predicate, message) => {
  if (!key) return

  if (key.type === 'Identifier' || key.type === 'PrivateIdentifier') {
    reportName(context, key, key.name, predicate, message)
  } else if (key.type === 'Literal' && typeof key.value === 'string') {
    reportName(context, key, key.value, predicate, message)
  }
}

const checkFunction = (context, node, predicate, message) => {
  checkPattern(context, node.id, predicate, message)
  for (const parameter of node.params ?? []) {
    checkPattern(context, parameter, predicate, message)
  }
}

const checkMethod = (context, node, predicate, message) => {
  if (!node.computed) checkKey(context, node.key, predicate, message)
  checkFunction(context, node, predicate, message)
}

const checkMethodMembers = (context, members, predicate, message) => {
  for (const member of members ?? []) {
    if (member.type === 'TSMethodSignature' || member.type === 'TSDeclareMethod') {
      checkMethod(context, member, predicate, message)
    }
  }
}

const createVisitor = (predicate, message) => (context) => ({
  VariableDeclarator(node) {
    checkPattern(context, node.id, predicate, message)
  },
  FunctionDeclaration(node) {
    checkFunction(context, node, predicate, message)
  },
  FunctionExpression(node) {
    checkFunction(context, node, predicate, message)
  },
  ArrowFunctionExpression(node) {
    for (const parameter of node.params ?? []) {
      checkPattern(context, parameter, predicate, message)
    }
  },
  TSDeclareFunction(node) {
    checkFunction(context, node, predicate, message)
  },
  ClassDeclaration(node) {
    checkPattern(context, node.id, predicate, message)
    checkMethodMembers(context, node.body?.body, predicate, message)
  },
  ClassExpression(node) {
    checkPattern(context, node.id, predicate, message)
    checkMethodMembers(context, node.body?.body, predicate, message)
  },
  TSTypeAliasDeclaration(node) {
    checkPattern(context, node.id, predicate, message)
  },
  TSInterfaceDeclaration(node) {
    checkPattern(context, node.id, predicate, message)
    checkMethodMembers(context, node.body?.body, predicate, message)
  },
  TSTypeLiteral(node) {
    checkMethodMembers(context, node.members, predicate, message)
  },
  TSEnumDeclaration(node) {
    checkPattern(context, node.id, predicate, message)
  },
  TSEnumMember(node) {
    checkKey(context, node.id, predicate, message)
  },
  ObjectExpression(node) {
    for (const property of node.properties ?? []) {
      if (property.type === 'Property' && !property.computed) {
        checkKey(context, property.key, predicate, message)
      }
    }
  },
  PropertyDefinition(node) {
    if (!node.computed) checkKey(context, node.key, predicate, message)
  },
  MethodDefinition(node) {
    if (!node.computed) checkKey(context, node.key, predicate, message)
    // Normal methods are covered by FunctionExpression; bodyless declarations are not.
    if (node.value && !node.value.body) checkFunction(context, node.value, predicate, message)
  },
  TSPropertySignature(node) {
    if (!node.computed) checkKey(context, node.key, predicate, message)
  },
  CatchClause(node) {
    checkPattern(context, node.param, predicate, message)
  },
  TSModuleDeclaration(node) {
    if (!node.computed) checkKey(context, node.id, predicate, message)
  },
})

const plugin = {
  meta: {
    name: 'groupher-naming',
  },
  rules: {
    'no-kind-field': {
      meta: {
        type: 'suggestion',
        docs: {
          description: 'Ban category names containing the word "kind".',
        },
      },
      create: createVisitor(isKindName, KIND_MESSAGE),
    },
    'no-get-prefix': {
      meta: {
        type: 'suggestion',
        docs: {
          description: 'Ban the get_ prefix in declared names.',
        },
      },
      create: createVisitor(isGetName, GET_MESSAGE),
    },
  },
}

export default plugin
