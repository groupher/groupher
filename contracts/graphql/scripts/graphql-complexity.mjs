import { spawnSync } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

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

import { monitorDocuments, sharedDocuments } from '../../../codegen.ts'
import {
  DEFAULT_EFFECTIVE_PAGI_CONFIG,
  articlePagiRequest,
  firstOffsetPagi,
  toEffectivePagiConfig,
  toPagiGraphQLInput,
} from '../../../frontend/core/lib/pagination/params.ts'

const root = fileURLToPath(new URL('../../../', import.meta.url))
const read = (source) => fs.readFileSync(path.join(root, source), 'utf8')
const backend = 'backend/api'
const fixtures = 'contracts/graphql/fixtures'
const schema = buildSchema(read(`${backend}/schema.graphql`))
const codegenPaths = [
  ...new Set(
    [...sharedDocuments, ...monitorDocuments].flatMap((pattern) =>
      fs.globSync(pattern, { cwd: root }),
    ),
  ),
].sort()
const requiredInternalOperations = JSON.parse(read(`${fixtures}/required-internal-operations.json`))
const requiredPagination = JSON.parse(read(`${fixtures}/required-pagination-samples.json`))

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
    case 'UUID':
      return '00000000-0000-4000-8000-000000000001'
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

  const rows = []
  for (const generatedPath of [
    'frontend/core/lib/graphql/generated/graphql.ts',
    'frontend/core/lib/graphql/generated/monitor/graphql.ts',
  ]) {
    const generated = await import(pathToFileURL(path.join(root, generatedPath)).href)
    rows.push(
      ...Object.values(generated)
        .filter((document) => document.kind === Kind.DOCUMENT)
        .flatMap((document) => operationRows(document, sources, 'generated')),
    )
  }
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
  const { operations, sizes } = requiredPagination.zero_cost
  const pagination = { offset, cursor }
  for (const [name, modes] of Object.entries(operations)) {
    if (!definitions[name]) throw new Error(`缺少必测操作 ${name}: ${source}`)
    for (const mode of modes) {
      for (const size of sizes) {
        rows.push({
          entry: 'ordinary',
          kind: 'fixture',
          source,
          name,
          scenario: `${mode}-${size}`,
          variables: { pagi: pagination[mode](size) },
          document: print(definitions[name]),
          expected_score: 1 + size,
        })
      }
    }
    rows.push({
      entry: 'ordinary',
      kind: 'fixture',
      source,
      name,
      scenario: 'default',
      variables: {},
      document: print(definitions[name]),
      expected_score: 1 + DEFAULT_EFFECTIVE_PAGI_CONFIG.defaultSize,
    })
  }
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

function generatedOperation(generated, name) {
  const row = generated.find((sample) => sample.name === name && sample.scenario === 'default')
  if (!row) throw new Error(`缺少必测生成操作 ${name}`)
  return row
}

function directOffsetRows(generated) {
  const { operations, sizes } = requiredPagination.direct_offset
  return operations.flatMap((name) => {
    const row = generatedOperation(generated, name)
    return sizes.map((size) => ({
      ...row,
      scenario: `direct-offset-${size}`,
      variables: { ...row.variables, pagi: offset(size).offset },
    }))
  })
}

// 预算边界以实际生成文档为准，最大页用来观测公开合同可表达的请求。
function paginationBoundaries(generated) {
  const boundaries = JSON.parse(read(`${fixtures}/pagination-budget-boundaries.json`))
  const rows = Object.entries(boundaries).flatMap(
    ([name, { modes, last_allowed: lastAllowed }]) => {
      const row = generatedOperation(generated, name)
      const pagination = { offset, cursor }
      return modes.flatMap((mode) =>
        [20, lastAllowed, lastAllowed + 1, 100]
          .filter((size) => mode !== 'offset' || size !== 20)
          .map((size) => ({
            ...row,
            scenario: `budget-${mode}-${size}`,
            variables: { ...row.variables, pagi: pagination[mode](size) },
            expected: size <= lastAllowed ? 'success' : 'complexity',
          })),
      )
    },
  )
  const { operations, size } = requiredPagination.large_offset
  const largePageCallers = operations.map((name) => {
    const row = generatedOperation(generated, name)
    const variables =
      name === 'TicketTimelinePage'
        ? { ...row.variables, windowEnd: '2026-12-31T00:00:00Z' }
        : row.variables
    return {
      ...row,
      scenario: `caller-offset-${size}`,
      variables: { ...variables, pagi: offset(size) },
    }
  })
  return [...rows, ...largePageCallers]
}

// 复用 SSR 查询选项所调用的纯构造函数，并覆盖非平台默认值和 Cursor 模式。
function ssrRows(generated) {
  const community = 'frontend/community/src/server/community.ts'
  const dash = 'frontend/workspace/src/server/community.ts'
  const dashCms = 'frontend/workspace/src/server/cms.ts'
  const filter = { community: 'home' }
  const configs = {
    'route-inputs': DEFAULT_EFFECTIVE_PAGI_CONFIG,
    'alternate-route-inputs': { ...DEFAULT_EFFECTIVE_PAGI_CONFIG, defaultSize: 17, revision: 7 },
  }

  const articleCases = (config, scenario) => {
    const pagi = toPagiGraphQLInput(articlePagiRequest(filter, config))
    return Object.entries(requiredPagination.ssr_cursor.articles).map(([name, thread]) => [
      community,
      name,
      scenario,
      { filter, thread, pagi },
    ])
  }
  const cases = Object.entries(configs).flatMap(([scenario, config]) => [
    ...articleCases(config, scenario),
    [community, 'TicketKanban', scenario, { ...filter, pagi: firstOffsetPagi(config) }],
    [dashCms, 'TicketKanbanInternal', scenario, { ...filter, pagi: firstOffsetPagi(config) }],
  ])
  cases.push(
    ...articleCases(
      toEffectivePagiConfig({ pagiRevision: requiredPagination.ssr_cursor.revision }, true),
      'cursor-route-inputs',
    ),
    [dash, 'SessionState', 'route-inputs', {}],
  )

  return cases.map(([source, name, scenario, variables]) => {
    const row = generatedOperation(generated, name)
    return { ...row, source, kind: 'ssr', scenario, variables: { ...row.variables, ...variables } }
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
const internal = Object.keys(requiredInternalOperations).flatMap(internalRows)

const rows = deduplicate([
  ...generated,
  ...paginationBoundaries(generated),
  ...directOffsetRows(generated),
  ...ssrRows(generated),
  ...internal,
  ...fixtureRows(),
])

const processResult = spawnSync('mix', ['graphql.complexity', ...process.argv.slice(2)], {
  cwd: path.join(root, backend),
  env: { ...process.env, MIX_ENV: process.env.MIX_ENV ?? 'test' },
  input: JSON.stringify(rows),
  stdio: ['pipe', 'inherit', 'inherit'],
})
if (processResult.error) throw processResult.error
process.exitCode = processResult.status ?? 1
