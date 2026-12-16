import { spawnSync } from 'node:child_process'
import fs from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import {
  buildSchema,
  getNamedType,
  isEnumType,
  isInputObjectType,
  isListType,
  isNonNullType,
  Kind,
  parse,
  print,
  separateOperations,
  typeFromAST,
} from 'graphql'

const root = fileURLToPath(new URL('../../../', import.meta.url))
const read = (source) => fs.readFileSync(path.join(root, source), 'utf8')
const backend = 'backend/api'
const fixtures = 'contracts/graphql/fixtures'
const schema = buildSchema(read(`${backend}/schema.graphql`))
const codegen = read('codegen.ts').split('documents: [')[1].split('],')[0]
const codegenPaths = [
  ...new Set(
    [...codegen.matchAll(/'([^']+)'/g)].flatMap(([, pattern]) =>
      fs.globSync(pattern, { cwd: root }),
    ),
  ),
].sort()
const internalPaths = [
  'backend/assets-hub/src/generated-batch-do.ts',
  'backend/assets-hub/src/local-batch.ts',
  'backend/assets-hub/src/phoenix.ts',
  'backend/auth/src/auth.ts',
  'backend/import/src/lib/groupherGraphql.ts',
  'backend/import/src/lib/import/transport/phoenix/docsImport.ts',
  'backend/press/src/origin.ts',
  'frontend/community/src/server/mentionedComment.ts',
  'frontend/community/src/server/restrictedResource.ts',
]

function sampleValue(type) {
  if (isNonNullType(type)) return sampleValue(type.ofType)
  if (isListType(type)) return [sampleValue(type.ofType)]
  if (isEnumType(type)) return type.getValues()[0].name
  if (isInputObjectType(type)) {
    const fields = Object.values(type.getFields())
    if (type.isOneOf) {
      const field = fields[0]
      return { [field.name]: sampleValue(field.type) }
    }
    return Object.fromEntries(
      fields
        .filter((field) => isNonNullType(field.type) && field.defaultValue === undefined)
        .map((field) => [field.name, sampleValue(field.type)]),
    )
  }
  switch (type.name) {
    case 'Boolean':
      return true
    case 'Int':
    case 'BigInt':
      return 1
    case 'Float':
      return 1
    case 'ID':
      return '1'
    case 'DateTime':
      return '2026-12-16T00:00:00Z'
    case 'Json':
      return '{}'
    default:
      return 'fixture'
  }
}

function operationRows(document, source, kind) {
  const byOperation = separateOperations(document)
  return Object.entries(byOperation).flatMap(([name, definition]) => {
    const operation = definition.definitions.find((node) => node.kind === Kind.OPERATION_DEFINITION)
    const variables = {}
    const pages = {}
    for (const variable of operation.variableDefinitions ?? []) {
      const variableName = variable.variable.name.value
      const type = typeFromAST(schema, variable.type)
      if (isNonNullType(type) && !variable.defaultValue) variables[variableName] = sampleValue(type)
      if (getNamedType(type)?.name === 'PagiInput') {
        pages[variableName] = { offset: { page: 1, size: 20 } }
      }
    }
    const base = {
      entry: 'ordinary',
      source: source[name] ?? source,
      kind,
      name,
      document: print(definition),
    }
    const rows = [{ ...base, scenario: 'default', variables }]
    if (Object.keys(pages).length) {
      rows.push({ ...base, scenario: 'offset-20', variables: { ...variables, ...pages } })
    }
    return rows
  })
}

async function generatedRows() {
  const sources = {}
  for (const source of codegenPaths) {
    const content = read(source)
    const documents = source.endsWith('.gql')
      ? [content]
      : [...content.matchAll(/\bgraphql\(\s*`([\s\S]*?)`\s*\)/g)].map((match) => match[1])
    for (const document of documents) {
      for (const definition of parse(document).definitions) {
        if (definition.kind !== Kind.OPERATION_DEFINITION) continue
        if (!definition.name) throw new Error(`生成操作未命名: ${source}`)
        const name = definition.name.value
        sources[name] ??= source
      }
    }
  }

  const generatedPath = 'frontend/core/lib/graphql/generated/graphql.ts'
  const code = stripTypeScriptTypes(
    read(generatedPath).replace(/^import .*TypedDocumentNode.*\n/m, ''),
  )
  const generated = await import(
    `data:text/javascript;base64,${Buffer.from(code).toString('base64')}`
  )
  const rows = Object.values(generated)
    .filter((document) => document.kind === Kind.DOCUMENT)
    .flatMap((document) => operationRows(document, sources, 'generated'))
  const names = new Set(rows.map(({ name }) => name))
  const missing = Object.keys(sources).filter((name) => !names.has(name))
  if (missing.length) throw new Error(`缺少必测生成操作: ${missing.join(', ')}`)
  return rows
}

function internalRows(source) {
  const content = read(source)
  const templates = new Map(
    [...content.matchAll(/const (\w+) = `([^`]+)`/g)].map(([, name, value]) => [name, value]),
  )
  const documents = [...content.matchAll(/`([^\x60]+)`/g)]
    .map((match) => match[1])
    .filter((template) => /^(?:"[^"\n]+"\s*)?(query|mutation)\s+\w+/.test(template.trim()))
  if (!documents.length) throw new Error(`缺少内部服务操作: ${source}`)
  return documents.flatMap((template) => {
    const document = template.replace(/\$\{(\w+)\}/g, (_, name) => {
      if (!templates.has(name)) throw new Error(`无法展开 ${source} 中的 ${name}`)
      return templates.get(name)
    })
    return operationRows(parse(document), source, 'internal')
  })
}

const offset = (size) => ({ offset: { page: 1, size } })
const cursor = (first) => ({ cursor: { first } })
const scenarios = {
  Pagination: {
    default: {},
    null: { pagi: null },
    'offset-20': { pagi: offset(20) },
    'cursor-20': { pagi: cursor(20) },
    'offset-max': { pagi: offset(100) },
    'cursor-max': { pagi: cursor(100) },
    'offset-missing-size': { pagi: { offset: {} } },
    'cursor-missing-first': { pagi: { cursor: {} } },
  },
  AlertReportPagination: {
    default: {},
    'offset-missing-size': { pagi: { offset: {} } },
    'offset-20': { pagi: offset(20) },
    'offset-50': { pagi: offset(50) },
    'offset-max': { pagi: offset(100) },
  },
  PaginationOffsetLiteral: { 'offset-20': {} },
  PaginationCursorLiteral: { 'cursor-20': {} },
  PaginationMetadata: { default: {}, 'offset-max': { pagi: offset(100) } },
  PaginationSelections: {
    'include-and-skip': { include: true, skip: true },
    'exclude-and-keep': { include: false, skip: false },
  },
  TicketNested: { default: {}, 'offset-20x10': { outer: offset(20), inner: offset(10) } },
  CommunityApplicationNested: {
    default: {},
    'offset-20x10': { outer: offset(20), inner: offset(10) },
  },
  CommunityDocTreeTrashNested: {
    default: {},
    'offset-20x10': { outer: offset(20), inner: offset(10) },
  },
  KanbanSingleColumn: { default: {}, 'offset-20': { pagi: offset(20) } },
  KanbanThreeColumns: { default: {}, 'offset-20': { pagi: offset(20) } },
}

function fixtureRows() {
  const source = `${fixtures}/pagination.gql`
  const definitions = separateOperations(parse(read(source)))
  const rows = Object.entries(scenarios).flatMap(([name, inputs]) => {
    if (!definitions[name]) throw new Error(`缺少必测操作 ${name}: ${source}`)
    return Object.entries(inputs).map(([scenario, variables]) => ({
      entry: 'ordinary',
      kind: 'fixture',
      source,
      name,
      scenario,
      variables,
      document: print(definitions[name]),
    }))
  })
  const multiSource = `${fixtures}/multiple-operations.gql`
  rows.push({
    entry: 'ordinary',
    kind: 'fixture',
    source: multiSource,
    name: 'ReplaySelected',
    scenario: 'operationName',
    variables: {},
    document: read(multiSource),
  })
  for (const variant of ['introspection', 'introspection-fallback']) {
    const ideSource = `${fixtures}/playground-${variant}.gql`
    rows.push({
      entry: 'ordinary',
      kind: 'ide',
      source: ideSource,
      name: 'IntrospectionQuery',
      scenario: variant,
      variables: {},
      document: read(ideSource),
    })
  }
  return rows
}

// Select the generated documents invoked by the SSR code and supply the route variables.
function ssrRows(generated) {
  const community = 'frontend/community/src/server/community.ts'
  const dash = 'frontend/dash/src/server/community.ts'
  const dashCms = 'frontend/dash/src/server/cms.ts'
  const cases = [
    [community, 'PagedPosts', { filter: { community: 'home' }, thread: 'POST', pagi: offset(20) }],
    [
      community,
      'PagedChangelogs',
      { filter: { community: 'home' }, thread: 'CHANGELOG', pagi: offset(20) },
    ],
    [community, 'TicketKanban', { community: 'home', pagi: offset(20) }],
    [dashCms, 'TicketKanbanInternal', { community: 'home', pagi: offset(20) }],
    [dash, 'SessionState', {}],
  ]
  return cases.map(([source, name, variables]) => {
    const row = generated.find((sample) => sample.name === name && sample.scenario === 'default')
    if (!row) throw new Error(`缺少 SSR 操作 ${name}: ${source}`)
    return {
      ...row,
      source,
      kind: 'ssr',
      scenario: 'route-inputs',
      variables: { ...row.variables, ...variables },
    }
  })
}

function deduplicate(rows) {
  const byInput = new Map()
  for (const row of rows) {
    const key = JSON.stringify([row.entry, row.document, row.name, row.scenario, row.variables])
    const existing = byInput.get(key)
    if (!existing) {
      byInput.set(key, row)
    } else if (row.source !== existing.source) {
      existing.source = `${existing.source}, ${row.source}`
    }
  }
  return [...byInput.values()]
}

const generated = await generatedRows()
const internal = internalPaths.flatMap(internalRows)
const requiredAssetOperations = [
  'completeCommunityAssetUpload',
  'completeCommunityApplicationLogoUpload',
  'communityAssetOriginInfo',
  'communityApplicationLogoOriginInfo',
]
for (const name of requiredAssetOperations) {
  if (
    !internal.some(
      (sample) => sample.source === 'backend/assets-hub/src/phoenix.ts' && sample.name === name,
    )
  ) {
    throw new Error(`缺少 Assets Hub 操作 ${name}: backend/assets-hub/src/phoenix.ts`)
  }
}

const rows = deduplicate([...generated, ...ssrRows(generated), ...internal, ...fixtureRows()])

const processResult = spawnSync('mix', ['graphql.complexity', ...process.argv.slice(2)], {
  cwd: path.join(root, backend),
  env: { ...process.env, MIX_ENV: process.env.MIX_ENV ?? 'test' },
  input: JSON.stringify(rows),
  stdio: ['pipe', 'inherit', 'inherit'],
})
if (processResult.error) throw processResult.error
process.exitCode = processResult.status ?? 1
