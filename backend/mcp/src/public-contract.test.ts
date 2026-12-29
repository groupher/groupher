import { expect, it, vi } from 'vitest'
import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { InMemoryTransport } from '@modelcontextprotocol/sdk/inMemory.js'
import { publicTools, PUBLIC_TOOLS } from './public-contract.ts'
import { createServer } from './server.ts'
import { createToolHandlers } from './tools.ts'

it('derives a new query and its inputs from the provider contract', async () => {
  const tools = publicTools(`
    type Query { sample(community: String!, days: Int = 7): Result! }
    type Result { title: String!, items: [Item!]! }
    union Item = Text | Count
    type Text { value: String! }
    type Count { count: Int! }
  `, {'Query.sample': { scope: 'community', action: 'analysis.web.read', effect: 'read', locator: ['community'], limits: {} }})
  const [tool] = tools
  expect(tool.name).toBe('sample')
  expect(tool.wireInput.safeParse({community: 'xx'}).success).toBe(true)
  expect(tool.wireInput.safeParse({community: 'xx',days: null}).success).toBe(false)
  const query = tool.build({community: 'xx', selection: 'items { ... on Count { count } ... on Text { alias: value } }'})
  const data = {sample: {items: [{count: 1}, {alias: 'text'}]}}
  expect(query.read({ sample: { items: [{ groupherType: 'Count', count: 1 }, { groupherType: 'Text', alias: 'text' }] } })).toEqual(data)
  expect(() => query.read({sample: {items: [{groupherType: 'Count', count: '1'}]}})).toThrow()

  const registry = [...PUBLIC_TOOLS, ...tools]
  const handlers = createToolHandlers({
    query: async (document: string) => document.includes('authorizedCommunities')
      ? { authorizedCommunities: [{ capabilities: ['analysis.web.read'] }] }
      : { sample: { title: 'Sample', items: [{ groupherType: 'Count', count: 1 }] } },
  } as never, undefined, registry)
  const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair()
  const client = new Client({ name: 'contract', version: '1' })
  const manifest = registry.map(entry => ({ ...entry, annotations: { readOnlyHint: entry.effect === 'read' } }))
  const server = createServer(handlers, undefined, undefined, undefined, manifest)
  await server.connect(serverTransport)
  await client.connect(clientTransport)
  try {
    expect((await client.listTools()).tools.map(entry => entry.name)).toContain('sample')
    for (const selection of ['title', 'items { ... on Count { count } }']) {
      const response = await client.callTool({ name: 'sample', arguments: { community: 'xx', selection } })
      expect(response.isError).not.toBe(true)
    }
  } finally {
    await client.close()
  }
})

it('binds one root and validates the actual selection before transport', async () => {
  const query = vi.fn(async () => ({analysisTrendsOverview: {status: 'ok'}}))
  const handlers = createToolHandlers({ query } as never)
  const tool = PUBLIC_TOOLS.find(t => t.operation === 'Query.analysisTrendsOverview')!
  const input = {community: 'xx', selection: 'status'}
  expect(await handlers.execute(tool.name, input)).toEqual({analysisTrendsOverview: {status:'ok'}})
  expect(query.mock.calls[0][1]).toEqual({community:'xx'})
  for (const selection of ['missing', 'status } sessionState { isValid', 'status } } query { __typename #']) {
    await expect(handlers.execute(tool.name, {...input, selection})).rejects.toThrow()
  }
  expect(query).toHaveBeenCalledTimes(1)
  expect(() => tool.build({ ...input, selection: 'alias: status range { days }' }).read({analysisTrendsOverview:{alias:'ok',range:null}})).not.toThrow()
})

it('lists and invokes the generated tools over MCP', async () => {
  const handlers = createToolHandlers({query: async (query: string) => query.includes('authorizedCommunities') ? {authorizedCommunities:[{capabilities:['analysis.web.read']}]} : {analysisTrendsOverview:{status:'ok'}}} as never)
  const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair()
  const client = new Client({name:'contract',version:'1'})
  const server = createServer(handlers)
  await server.connect(serverTransport)
  await client.connect(clientTransport)
  const tools = await client.listTools()
  expect(tools.tools.map(t => t.name)).toContain('analysis_trends_overview')
  const tool = PUBLIC_TOOLS.find(t => t.name === 'analysis_trends_overview')!
  const directParse = vi.spyOn(tool.wireInput, 'safeParse')
  const response = await client.callTool({name:'analysis_trends_overview',arguments:{community:'xx',selection:'status'}})
  expect(response.isError).not.toBe(true)
  expect(directParse).not.toHaveBeenCalled()
  await expect(handlers.execute(tool.name, {community: 'xx', days: 91})).rejects.toThrow()
  expect(directParse).toHaveBeenCalledTimes(1)
  directParse.mockRestore()
  await client.close()
})

it('merges repeated response names across nested lists, aliases and fragments', () => {
  const ticket = PUBLIC_TOOLS.find(t => t.name === 'ticket_internal')!
  const data = { ticketInternal: { assignees: [{ user: { login: 'one' }, __typename: 'TicketAssignee' }] } }
  const query = ticket.build({ community: 'home', id: '1',
    selection: 'assignees { user { login } } assignees { __typename }' })
  expect(query.read(data)).toEqual(data)

  const merged = ticket.build({ community: 'home', id: '1', selection: `
    { people: assignees { person: user { login } } ...Members }
    fragment Members on Ticket {
      people: assignees { ... on TicketAssignee { person: user { __typename } } }
    }
  ` })
  const response = { ticketInternal: { people: ['one', 'two'].map(login => ({
    person: { login, __typename: 'CommonUser' },
  })) } }
  expect(merged.read(response)).toEqual(response)
})

it('rejects conditional fields and fragments before sending a write', async () => {
  const query = vi.fn()
  const handlers = createToolHandlers({ query } as never, {
    channel: 'manual_stdio', environment: { GROUPHER_MCP_MANUAL_COMMANDS_ENABLED: 'true' },
  })
  const variables = {
    community: 'home', id: '00000000-0000-4000-8000-000000000001',
    commandId: '00000000-0000-4000-8000-000000000002', expectedWorkflowVersion: 1, rank: 450,
  }
  for (const selection of [
    'id ... on Ticket @skip(if: true) { title }',
    '{ id ...Title @include(if: false) } fragment Title on Ticket { title }',
    'id title @skip(if: true)', 'id plainText',
  ]) {
    await expect(handlers.execute('move_ticket', { ...variables, selection })).rejects.toMatchObject({
      code: 'INVALID_SELECTION',
    })
  }
  expect(query).not.toHaveBeenCalled()
})

it('keeps all command projections free of ticket body text', () => {
  const writes = PUBLIC_TOOLS.filter(t => t.effect === 'write')
  expect(writes).toHaveLength(16)
  for (const tool of writes) {
    expect(tool.defaultSelection).not.toContain('plainText')
    expect(() => tool.build({ selection: 'plainText' })).toThrow()
  }
})

it('selects bounded useful data across pages, columns and analytics', async () => {
  for (const [name, fields] of [
    ['ticket_kanban', ['todo', 'wip', 'done', 'entries', 'title']],
    ['ticket_kanban_internal', ['todo', 'wip', 'done', 'entries', 'id']],
    ['ticket_timeline', ['entries', 'title', 'hasNextPage']],
    ['comment_page', ['entries', 'innerId']],
    ['analysis_trend_pages', ['status', 'items', 'value', 'metrics']],
    ['analysis_trends_overview', ['status', 'summary', 'pageviews', 'value']],
  ] as const) {
    const tool = PUBLIC_TOOLS.find(t => t.name === name)!
    const variables = name === 'comment_page'
      ? { article: { community: 'home', thread: 'POST', innerId: '1' } }
      : name === 'ticket_timeline'
        ? { community: 'home', windowStart: '2026-01-01T00:00:00Z', windowEnd: '2026-01-02T00:00:00Z' }
        : name === 'analysis_trend_pages' ? { community: 'home', dimension: 'PATH' } : { community: 'home' }
    const query = tool.build(variables)
    for (const field of fields) expect(query.document).toContain(field)
    expect(query.document).not.toContain('__typename')
    expect(query.document).not.toContain('draftContent')
    const request = vi.fn(async () => {
      const columns = Object.fromEntries(['todo', 'wip', 'done'].map(key => [key, { entries: [] }]))
      return {
        ticketKanban: columns, ticketKanbanInternal: columns, ticketTimeline: { entries: [], hasNextPage: false },
        commentPage: { entries: [], pinnedEntries: [] },
        analysisTrendPages: { status: 'ok', items: [], error: null },
        analysisTrendsOverview: { status: 'ok', provider: 'umami', summary: null, chart: null, range: null },
      }
    })
    const handlers = createToolHandlers({ query: request } as never)
    const result = await handlers.execute(name, variables)
    expect(request).toHaveBeenCalledWith(query.document, query.variables, undefined, false)
    expect(result).toHaveProperty(tool.operation.split('.')[1])
  }
})

it('bounds recursive defaults and skips fields requiring arguments', () => {
  const [tool] = publicTools(`
    type Query { tree: Node! }
    type Node { id: ID!, children: [Node!]!, secret(key: String!): String, detail: Detail }
    type Detail { title: String, parent: Node }
  `, { 'Query.tree': { scope: 'community', action: 'analysis.web.read', effect: 'read', locator: [], limits: {} } })
  expect(tool.defaultSelection).toBe('id detail { title }')
  const query = tool.build({})
  expect(query.read({ tree: { id: '1', detail: { title: 'Root' } } })).toEqual({
    tree: { id: '1', detail: { title: 'Root' } },
  })
})

it('keeps cursor fragments on abstract results without exposing the transport type key', () => {
  const tool = PUBLIC_TOOLS.find(entry => entry.name === 'comment_page')!
  const input = { article: { community: 'home', thread: 'POST', innerId: '1' } }
  const request = tool.build({ ...input, selection: 'pageInfo { hasNextPage ... on CursorPageInfo { endCursor } }' })
  const pageInfo = { hasNextPage: true, endCursor: 'next' }
  const payload = (info: unknown) => ({ commentPage: { pageInfo: info } })
  expect(request.read(payload({ ...pageInfo, groupherType: 'CursorPageInfo' }))).toEqual(payload(pageInfo))
  expect(request.document).toContain('groupherType: __typename')
  expect(request.read(payload({ hasNextPage: false, groupherType: 'OffsetPageInfo' }))).toEqual(payload({ hasNextPage: false }))
  expect(() => request.read(payload({ hasNextPage: true, groupherType: 'CursorPageInfo' }))).toThrow()
  const aliased = tool.build({ ...input, selection: 'pageInfo { groupherType: hasNextPage kind: __typename }' })
  expect(aliased.document).toContain('groupherType1: __typename')
  const selected = { groupherType: true, kind: 'CursorPageInfo' }
  expect(aliased.read(payload({ ...selected, groupherType1: selected.kind }))).toEqual(payload(selected))
})
