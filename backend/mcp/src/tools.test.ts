import { describe, expect, it, vi } from 'vitest'
import { createGraphqlClient, McpGraphqlError } from './client.ts'
import { createToolHandlers } from './tools.ts'

const input = {
  community: 'home', commandId: '00000000-0000-4000-8000-000000000001',
  postId: '00000000-0000-4000-8000-000000000002', selection: 'title',
}

function handlers(fetchImpl: typeof fetch, enabled = true) {
  return createToolHandlers(createGraphqlClient({
    endpoint: 'https://phoenix.invalid/mcp/graphql', token: 'test', fetchImpl,
  }), {channel:'manual_stdio', environment:{GROUPHER_MCP_MANUAL_COMMANDS_ENABLED:String(enabled)}})
}

describe('dynamic operations', () => {
  it('fails before transport when disabled or the public view is exceeded', async () => {
    const fetchImpl = vi.fn()
    await expect(handlers(fetchImpl, false).execute('create_ticket_from_post', input)).rejects.toThrow()
    await expect(handlers(fetchImpl).execute('ticket', {community:'home',innerId:1,selection:'draftContent { title }'})).rejects.toThrow()
    await expect(handlers(fetchImpl).execute('ticket_page_internal', {community:'home',pagi:{offset:{size:21}}})).rejects.toThrow()
    expect(fetchImpl).not.toHaveBeenCalled()
  })

  it('uses the same command ID after a lost response and preserves committed partial results', async () => {
    const fetchImpl = vi.fn()
      .mockRejectedValueOnce(new Error('lost response'))
      .mockResolvedValueOnce(Response.json({data:{createTicketFromPost:null},errors:[{message:'field failed'}],extensions:{command:'committed'}}))
      .mockResolvedValueOnce(Response.json({data:{createTicketFromPost:{title:'Draft'}},extensions:{command:'committed'}}))
    const client = handlers(fetchImpl)
    await expect(client.execute('create_ticket_from_post', input)).rejects.toThrow()
    expect(await client.execute('create_ticket_from_post', input)).toEqual({
      command:'committed', data:{createTicketFromPost:null}, errors:[{message:'field failed'}],
    })
    expect(await client.execute('create_ticket_from_post', input)).toEqual({command:'committed',data:{createTicketFromPost:{title:'Draft'}}})
    for (const [,init] of fetchImpl.mock.calls) {
      expect(JSON.parse(init.body).variables).toEqual({community:input.community,commandId:input.commandId,postId:input.postId})
    }
  })

  it('filters unselected fields even when a write has committed with errors', async () => {
    const client = handlers(async () => Response.json({
      data: { createTicketFromPost: { title: 'Draft', publicationPreview: 'hidden' } },
      errors: [{ message: 'Failed to resolve a field' }],
      extensions: { command: 'committed' },
    }))
    expect(await client.execute('create_ticket_from_post', input)).toEqual({
      data: { createTicketFromPost: { title: 'Draft' } },
      errors: [{ message: 'Failed to resolve a field' }],
      command: 'committed',
    })
  })

  it('distinguishes rejection, business failure and missing evidence', async () => {
    for (const [state,code] of [['rejected','COMMAND_REJECTED'], ['failed','COMMAND_FAILED'], [undefined,'COMMAND_UNKNOWN']]) {
      const client = handlers(async () => Response.json({errors:[{message:'invalid'}],extensions:{command:state}}))
      await expect(client.execute('create_ticket_from_post', input)).rejects.toMatchObject({code})
    }
  })

  it('bounds UTF-8, windows, input shape and internal updates', async () => {
    const fetchImpl = vi.fn()
    const client = handlers(fetchImpl)
    await expect(client.execute('create_ticket_from_post', {...input,title:'文'.repeat(68)})).rejects.toThrow()
    await expect(client.execute('add_ticket_update', {community:'home',commandId:input.commandId,id:input.postId,body:'x',visibility:'PUBLIC',expectedWorkflowVersion:1})).rejects.toThrow()
    await expect(client.execute('ticket_timeline', {community:'home',windowStart:'2026-01-01T00:00:00Z',windowEnd:'2026-06-01T00:00:00Z'})).rejects.toThrow()
    await expect(client.execute('update_ticket', {community:'home',commandId:input.commandId,id:input.postId,expectedWorkflowVersion:1})).rejects.toThrow()
    expect(fetchImpl).not.toHaveBeenCalled()
  })

  it('retains quota guidance and typed errors', async () => {
    const client = handlers(async () => new Response(null,{status:429,headers:{'Retry-After':'2'}}))
    await expect(client.execute('session_state', {})).rejects.toThrow(McpGraphqlError)
  })
})
