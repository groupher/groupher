import { parse } from '@babel/parser'

const entry = /^@groupher\/icons\/site(?:\/[A-Za-z][A-Za-z0-9]*)?$/
const emptyIcon = '__GroupherDiagnosticEmptySystemIcon'

function staticMembers(node: unknown, alias: string, members = new Set<string>()): Set<string> {
  if (!node || typeof node !== 'object') return members
  const item = node as Record<string, unknown>
  if (['MemberExpression', 'JSXMemberExpression'].includes(item.type as string) && !item.computed) {
    const object = item.object as { type: string; name: string }
    const property = item.property as { type: string; name: string }
    if (
      ['Identifier', 'JSXIdentifier'].includes(object.type) &&
      object.name === alias &&
      ['Identifier', 'JSXIdentifier'].includes(property.type)
    ) {
      members.add(property.name)
    }
  }
  for (const child of Object.values(item)) staticMembers(child, alias, members)
  return members
}

/**
 * Replaces the system icon imports in a diagnostic compile while preserving the application's
 * conditional rendering, routes, and other imports. Zero-reference builds are never deployable.
 */
export function withoutSystemIcons(input: string, filename: string): string | null {
  if (!input.includes('@groupher/icons/site')) return null
  const extension = filename.split('?')[0].split('.').at(-1) ?? ''
  const file = parse(input, {
    sourceType: 'unambiguous',
    plugins: [
      ...(/[cm]?tsx?$/.test(extension) ? ['typescript' as const] : []),
      ...(/(?:js|jsx|tsx)$/.test(extension) ? ['jsx' as const] : []),
      'decorators-legacy',
    ],
  })
  const edits: { start: number; end: number; replacement: string }[] = []
  let hasComponent = false

  for (const item of file.program.body) {
    if (
      item.type !== 'ImportDeclaration' ||
      item.importKind === 'type' ||
      !entry.test(item.source.value)
    ) {
      continue
    }

    const variables: string[] = []
    for (const binding of item.specifiers) {
      if (binding.type === 'ImportNamespaceSpecifier') {
        const names = [...staticMembers(file.program, binding.local.name)].sort()
        const members = names.map((name) => `${name}: ${emptyIcon}`)
        variables.push(`const ${binding.local.name} = { ${members.join(', ')} }`)
      } else if (binding.type !== 'ImportSpecifier' || binding.importKind !== 'type') {
        variables.push(`const ${binding.local.name} = ${emptyIcon}`)
      }
    }

    hasComponent ||= variables.length > 0
    edits.push({ start: item.start ?? 0, end: item.end ?? 0, replacement: variables.join(';\n') })
  }

  if (!edits.length) return null
  const transformed = edits
    .reverse()
    .reduce(
      (source, edit) => source.slice(0, edit.start) + edit.replacement + source.slice(edit.end),
      input,
    )
  return hasComponent ? `${transformed}\nfunction ${emptyIcon}() { return null }\n` : transformed
}
