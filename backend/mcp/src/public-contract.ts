import {
  buildSchema, validateSchema, parse, parseType, OperationTypeNode, print, validate, getNamedType, isLeafType, isNonNullType,
  isListType, isInputObjectType, isEnumType, isObjectType, isAbstractType, Kind, TypeInfo, visit, visitWithTypeInfo,
  type GraphQLInputType, type GraphQLOutputType, type GraphQLSchema, type GraphQLField,
  type DocumentNode, type FieldNode, type NameNode, type VariableNode, type SelectionSetNode, type FragmentDefinitionNode,
} from 'graphql'
import { z } from 'zod'
import sdl from '../../../packages/contracts/operations/public.graphql?raw'
import operations from '../../../packages/contracts/operations/operations.generated.json' with { type: 'json' }
import { McpGraphqlError } from './client.ts'

type Rule = { min?: number; max?: number; nonblank?: boolean; nullable?: boolean; only?: (string | number | boolean)[]; item?: Rule; [k: string]: unknown }
type Operation = { observation?: {summary: Record<string, unknown>; feedback: boolean}; scope: 'community' | 'identity' | 'public'; action: string; effect: 'read' | 'write'; locator: string[]; views?: Record<string, string[]>; limits: Record<string, Rule> }

function input(type: GraphQLInputType, rule: Rule = {}, seen = new Set<string>()): z.ZodType {
  if (isNonNullType(type)) return input(type.ofType, rule, seen)
  if (isListType(type)) {
    let list = z.array(input(type.ofType, rule.item, seen))
    if (rule.min !== undefined) list = list.min(rule.min)
    if (rule.max !== undefined) list = list.max(rule.max)
    return list
  }
  if (isInputObjectType(type)) {
    if (seen.has(type.name)) return z.lazy(() => input(type, rule))
    const next = new Set(seen).add(type.name)
    const fields = Object.values(type.getFields()).filter(f => !rule.only || rule.only.includes(f.name))
    const shape = Object.fromEntries(fields.map(f => [
      f.name, argument(f, rule[f.name] as Rule, next)
    ]))
    const schema = z.strictObject(shape)
    return type.isOneOf ? schema.refine(value => Object.keys(value).length === 1 && Object.values(value)[0] != null) : schema
  }
  if (isEnumType(type)) return z.enum(type.getValues().filter(v => !rule.only || rule.only.includes(v.name.toLowerCase())).map(v => v.name))
  if (type.name === 'UUID') return z.uuid()
  if (rule.localId) return z.string().regex(/^[1-9][0-9]{0,9}$/)
  if (rule.only?.length) return z.literal(rule.only)
  if (type.name === 'Boolean') return z.boolean()
  if (type.name === 'Int') return z.number().int().min(rule.min ?? -2147483648).max(rule.max ?? 2147483647)
  if (type.name === 'Float') return z.number()
  if (type.name === 'DateTime') return z.iso.datetime({offset: true})
  if (type.name === 'JSON') return z.json()
  let text = z.string()
  if (rule.min !== undefined) text = text.min(rule.min)
  if (rule.max !== undefined) text = text.max(rule.max)
  return text.refine(value => {
    const length = new TextEncoder().encode(value).length
    return length >= (rule.min ?? 0) && length <= (rule.max ?? Infinity) && (!rule.nonblank || value.trim() !== '')
  }, 'Invalid UTF-8 length or blank value')
}

function argument(field: {type: GraphQLInputType; description?: string | null; astNode?: { defaultValue?: unknown } | null}, rule: Rule = {}, seen = new Set<string>()) {
  let value = input(field.type, rule, seen)
  if (rule.nullable) value = value.nullable()
  if (!rule.required && (!isNonNullType(field.type) || field.astNode?.defaultValue !== undefined)) value = value.optional()
  if (rule.only?.length === 1 && field.type.toString() === 'Boolean') value = value.default(rule.only[0])
  return field.description ? value.describe(field.description) : value
}

const preferred = ['id', 'innerId', 'title', 'login', 'slug', 'status', 'workflowVersion',
  'isValid', 'entries', 'items', 'summary', 'value', 'label', 'pageviews', 'visitors', 'visits']

function defaults(type: GraphQLOutputType, operation: Operation): string {
  const { views } = operation
  let remaining = 24
  function select(value: GraphQLOutputType, depth: number, path: Set<string>): string {
    const named = getNamedType(value)
    if (!isObjectType(named) || path.has(named.name) || !depth) return ''
    const next = new Set(path).add(named.name)
    const fields = Object.values(named.getFields()).filter(field =>
      !field.args.some(arg => isNonNullType(arg.type) && !arg.astNode?.defaultValue) &&
      (!views?.[named.name] || views[named.name].includes(field.name)))
    const priority = (field: GraphQLField<unknown, unknown>) => {
      const position = preferred.indexOf(field.name)
      return position < 0 ? preferred.length : position
    }
    fields.sort((a, b) => priority(a) - priority(b))
    const parts: string[] = []
    for (const field of fields.filter(f => isLeafType(getNamedType(f.type))).slice(0, 3)) {
      if (!remaining) break
      remaining--
      parts.push(field.name)
    }
    let branches = 0
    for (const field of fields) {
      if (remaining < 2 || branches === 3 || depth === 1) break
      if (!isObjectType(getNamedType(field.type))) continue
      remaining--
      const children = select(field.type, depth - 1, next)
      if (!children) {
        remaining++
        continue
      }
      parts.push(field.name + ' { ' + children + ' }')
      branches++
    }
    return parts.join(' ')
  }
  return select(type, operation.effect === 'write' ? 1 : 3, new Set()) || '__typename'
}

function request(schema: GraphQLSchema, field: GraphQLField<unknown, unknown>, operation: Operation, input: Record<string, unknown>, defaultSelection: string) {
  const { selection, ...variables } = input
  const args = field.args.filter(arg => Object.hasOwn(variables, arg.name))
  const name = (value: string): NameNode => ({ kind: Kind.NAME, value })
  const variable = (value: string): VariableNode => ({ kind: Kind.VARIABLE, name: name(value) })
  const operationType = operation.effect === 'read' ? OperationTypeNode.QUERY : OperationTypeNode.MUTATION
  let selectionSet: SelectionSetNode | undefined
  const fragments = new Map<string, FragmentDefinitionNode>()
  if (!isLeafType(getNamedType(field.type))) {
    const fields = selection ?? defaultSelection
    const source = typeof fields === 'string' && fields.trimStart().startsWith('{') ? fields : '{ ' + fields + ' }'
    const parsed = parse(source, { maxTokens: 2048 })
    const selected = parsed.definitions[0]
    if (selected.kind !== Kind.OPERATION_DEFINITION || selected.name || selected.operation !== OperationTypeNode.QUERY || selected.directives?.length || selected.variableDefinitions?.length) {
      throw new Error('Expected one selection set')
    }
    for (const fragment of parsed.definitions.slice(1)) {
      if (fragment.kind !== Kind.FRAGMENT_DEFINITION || fragments.has(fragment.name.value)) {
        throw new Error('Expected only fragment definitions after the selection set')
      }
      fragments.set(fragment.name.value, fragment)
    }
    selectionSet = selected.selectionSet
  }
  const root: FieldNode = {
    kind: Kind.FIELD,
    name: name(field.name),
    arguments: args.map(arg => ({ kind: Kind.ARGUMENT, name: name(arg.name), value: variable(arg.name) })),
    selectionSet,
  }
  const doc: DocumentNode = {
    kind: Kind.DOCUMENT,
    definitions: [{
      kind: Kind.OPERATION_DEFINITION,
      operation: operationType,
      variableDefinitions: args.map(arg => ({
        kind: Kind.VARIABLE_DEFINITION, variable: variable(arg.name), type: parseType(String(arg.type)),
      })),
      selectionSet: { kind: Kind.SELECTION_SET, selections: [root] },
    }, ...fragments.values()],
  }
  const errors = validate(schema, doc)
  if (errors.length) throw new Error(errors[0].message)
  // Keep the caller’s selection for projection. Only the transport needs the concrete type.
  const keys = new Set<string>()
  visit(doc, { Field(node) { keys.add(node.alias?.value ?? node.name.value) } })
  let typeKey = 'groupherType'
  for (let i = 1; keys.has(typeKey); i++) typeKey = 'groupherType' + i
  const info = new TypeInfo(schema)
  const transport = visit(doc, visitWithTypeInfo(info, {
    Directive() {
      throw new Error('Conditional selection is not supported')
    },
    Field(node) {
      const parent = info.getParentType()
      const allowed = parent && operation.views?.[parent.name]
      if (allowed && !allowed.includes(node.name.value) && node.name.value !== '__typename') throw new Error('Field outside the permitted view: ' + node.name.value)
      const type = info.getType()
      if (type && isAbstractType(getNamedType(type)) && node.selectionSet) {
        const discriminator: FieldNode = { kind: Kind.FIELD, alias: name(typeKey), name: name('__typename') }
        return { ...node, selectionSet: { ...node.selectionSet, selections: [...node.selectionSet.selections, discriminator] } }
      }
    }
  }))
  return {typeKey, document: print(transport), variables, selection: root.selectionSet, fragments}
}

function result(schema: GraphQLSchema, type: GraphQLOutputType, value: unknown, selection: SelectionSetNode | undefined, fragments: Map<string, FragmentDefinitionNode>, typeKey: string): unknown {
  if (isNonNullType(type)) {
    if (value == null) throw new Error('Missing required value')
    return result(schema, type.ofType, value, selection, fragments, typeKey)
  }
  if (value === null) return null
  if (isListType(type)) {
    if (!Array.isArray(value)) throw new Error('Expected list')
    return value.map(v => result(schema, type.ofType, v, selection, fragments, typeKey))
  }
  if (isLeafType(type)) {
    if (isEnumType(type) && !type.getValue(String(value))) throw new Error('Invalid enum')
    const expected = ['Int','Float'].includes(type.name) ? 'number' : type.name === 'Boolean' ? 'boolean' : 'string'
    if (type.name === 'Int' && !Number.isInteger(value)) throw new Error('Invalid integer')
    if (type.name === 'BigInt' && !/^-?[0-9]+$/.test(String(value))) throw new Error('Invalid BigInt')
    if (type.name !== 'JSON' && typeof value !== expected) throw new Error('Invalid scalar')
    return value
  }
  if (!selection || !value || typeof value !== 'object' || Array.isArray(value)) throw new Error('Expected object')
  const data = value as Record<string, unknown>
  const variant = isAbstractType(type)
    ? schema.getPossibleTypes(type).find(candidate => candidate.name === data[typeKey])
    : type
  if (!variant) throw new Error('Invalid abstract result type')
  const fields = new Map<string, FieldNode[]>()
  const visited = new Set<string>()
  const collect = (set: SelectionSetNode) => {
    for (const node of set.selections) {
      if (node.kind === Kind.FIELD) {
        const key = node.alias?.value ?? node.name.value
        const group = fields.get(key) ?? []
        group.push(node)
        fields.set(key, group)
        continue
      }
      if (node.kind === Kind.FRAGMENT_SPREAD) {
        if (visited.has(node.name.value)) continue
        visited.add(node.name.value)
      }
      const fragment = node.kind === Kind.FRAGMENT_SPREAD ? fragments.get(node.name.value)! : node
      const condition = fragment.typeCondition && schema.getType(fragment.typeCondition.name.value)
      if (!condition || condition === variant || (isAbstractType(condition) && schema.isSubType(condition, variant))) {
        collect(fragment.selectionSet)
      }
    }
  }
  collect(selection)
  return Object.fromEntries([...fields].map(([key, group]) => {
    if (!Object.hasOwn(data, key)) throw new Error('Missing field')
    const name = group[0].name.value
    if (name === '__typename') {
      if (data[key] !== variant.name) throw new Error('Invalid type')
      return [key, data[key]]
    }
    const selections = group.flatMap(node => node.selectionSet?.selections ?? [])
    const merged = selections.length ? { kind: Kind.SELECTION_SET, selections } as const : undefined
    return [key, result(schema, variant.getFields()[name].type, data[key], merged, fragments, typeKey)]
  }))
}

export function publicTools(source: string, metadata: Record<string, Operation>) {
  const schema = buildSchema(source)
  const errors = validateSchema(schema)
  if (errors.length) throw errors[0]
  return Object.entries(metadata).map(([key, operation]) => {
    const [root, fieldName] = key.split('.')
    const field = (root === 'Query' ? schema.getQueryType() : schema.getMutationType())?.getFields()[fieldName]
    if (!field || (root === 'Query') !== (operation.effect === 'read')) throw new Error('Invalid contract ' + key)
    const shape: Record<string, z.ZodType> = Object.fromEntries(field.args.filter(arg => !operation.limits[arg.name]?.forbidden).map(arg => [
      arg.name, argument(arg, operation.limits[arg.name])
    ]))
    const type = getNamedType(field.type)
    const defaultSelection = defaults(field.type, operation)
    const available = isObjectType(type) ? Object.values(type.getFields()).filter(f => !operation.views?.[type.name] || operation.views[type.name].includes(f.name)).map(f => f.name) : []
    if (!isLeafType(type)) shape.selection = z.string().min(1).max(8192).optional().describe('GraphQL fields, or a selection set followed by named fragments. Fields: ' + available.join(', ') + '. Default: ' + defaultSelection)
    const name = fieldName.replace(/[A-Z]/g, ch => '_' + ch.toLowerCase())
    const channels = operation.effect === 'read'
      ? [{name: 'manual_stdio', clientFlags: [], originFlags: [], oauthScopes: []}, {name: 'hosted_oauth', clientFlags: [], originFlags: [], oauthScopes: ['mcp:read']}] as const
      : [{name: 'manual_stdio', clientFlags: ['GROUPHER_MCP_MANUAL_COMMANDS_ENABLED'], originFlags: ['MCP_MANUAL_COMMANDS_ENABLED'], oauthScopes: []}] as const

    const validateInput = (extra: Record<string, z.ZodType> = {}) => {
      const schema = z.strictObject({...shape, ...extra})
      const any = operation.limits.any as unknown as string[] | undefined
      const window = operation.limits.window as unknown as {start:string;stop:string;days:number} | undefined
      if (any) return schema.refine(value => any.some(key => Object.hasOwn(value,key)), 'Supply a field to change')
      if (window) return schema.refine(value => {
        const diff = Date.parse(String(value[window.stop])) - Date.parse(String(value[window.start]))
        return diff > 0 && diff <= window.days * 86400000
      }, 'Invalid time window')
      return schema
    }
    return {
      name, operation: key, title: fieldName, description: field.description || key, exposure: 'direct' as const,
      effect: operation.effect, scope: operation.scope, channels,
      requiredActions: operation.scope === 'identity' ? [] : [operation.action],
      inputSchema: shape, wireInput: validateInput(), validateInput,
      returnType: String(field.type), defaultSelection,
      summaryFields: Object.keys(operation.observation?.summary ?? {}),
      feedback: operation.observation?.feedback ?? false,
      build: (values: Record<string, unknown>) => {
        let query
        try { query = request(schema, field, operation, values, defaultSelection) }
        catch (error) { throw new McpGraphqlError(error instanceof Error ? error.message : 'Invalid selection', 400, 'INVALID_SELECTION') }
        return {
          ...query,
          read: (data: Record<string, unknown>) => {
            if (!Object.hasOwn(data, fieldName)) throw new Error('Invalid root result')
            const value = result(schema, field.type, data[fieldName], query.selection, query.fragments, query.typeKey)
            if (operation.scope === 'identity' && value === null) throw new Error('Missing identity')
            return { [fieldName]: value }
          }
        }
      }
    }
  })
}

export const PUBLIC_TOOLS = publicTools(sdl, operations as unknown as Record<string, Operation>)
