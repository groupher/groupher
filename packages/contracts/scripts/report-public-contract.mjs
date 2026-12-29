import { readFileSync } from 'node:fs'
import { buildSchema, validateSchema, getNamedType, isLeafType, isAbstractType, print } from 'graphql'

function signature(field) {
  const value = field.astNode?.defaultValue ? ' = ' + print(field.astNode.defaultValue) : ''
  const args = field.args?.length ? '(' + field.args.map(signature).join(', ') + ')' : ''
  return field.name + args + ':' + field.type + value
}
/** 从每个公开根收集可达类型、参数、授权和返回签名。 */
export function report(schema, operations) {
  const rows = {}
  const errors = validateSchema(schema)
  if (errors.length) throw errors[0]
  for (const [kind, root] of [['Query',schema.getQueryType()], ['Mutation',schema.getMutationType()]]) {
    for (const field of Object.values(root?.getFields() ?? {})) {
      const key = kind + '.' + field.name
      const entry = operations[key]
      if (!entry || entry.effect !== (kind === 'Query' ? 'read' : 'write')) throw new Error(key)
      const seen = new Set()
      const types = {}
      function collect(value) {
        const type = getNamedType(value)
        if (seen.has(type.name)) return
        seen.add(type.name)
        if (isLeafType(type)) {
          types[type.name] = type.getValues?.().map(v => v.name) ?? 'scalar'
          return
        }
        const fields = Object.values(type.getFields?.() ?? {})
        types[type.name] = fields.map(signature)
        if (isAbstractType(type)) {
          types[type.name].push(...schema.getPossibleTypes(type).map(member => 'member:' + member.name))
        }
        for (const child of fields) {
          collect(child.type)
          for (const arg of child.args ?? []) collect(arg.type)
        }
        if (isAbstractType(type)) for (const concrete of schema.getPossibleTypes(type)) collect(concrete)
      }
      collect(field.type)
      for (const arg of field.args) collect(arg.type)
      const channels = entry.effect === 'write' ? ['manual_mcp'] : ['manual_mcp', 'oauth']
      if (entry.profile === 'reporting') channels.unshift('api')
      rows[key] = {
        ...entry, channels, existingGrant: entry.scope === 'identity' ? null : entry.action,
        returns: String(field.type), arguments: field.args.map(signature), types
      }
    }
  }
  if (Object.keys(rows).length !== Object.keys(operations).length) throw new Error('Unmatched metadata')
  return rows
}

/** 返回与授权审查快照不同的根字段。 */
export function differences(before, rows) {
  const keys = new Set([...Object.keys(before), ...Object.keys(rows)])
  return [...keys].filter(key => JSON.stringify(before[key]) !== JSON.stringify(rows[key]))
}

if (import.meta.main) {
  const base = new URL('../operations/', import.meta.url)
  const schema = buildSchema(readFileSync(new URL('public.graphql', base), 'utf8'))
  const operations = JSON.parse(readFileSync(new URL('operations.generated.json', base), 'utf8'))
  const rows = report(schema, operations)
  const check = process.argv[2] === '--check'
  if (process.argv[2]) {
    const path = check ? new URL('../../../docs/migrations/evidence/public-contract-v2-reviewed.json', import.meta.url) : process.argv[2]
    const before = JSON.parse(readFileSync(path, 'utf8'))
    const changes = differences(before, rows)
    console.log(JSON.stringify(changes.map(key => ({
      key, before: before[key], after: rows[key], review: '核对已有 Grant 的资源、敏感字段与副作用'
    })), null, 2))
    if (check && changes.length) process.exitCode = 1
  } else {
    console.log(JSON.stringify(rows, null, 2))
  }
}
