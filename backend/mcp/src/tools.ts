import { McpGraphqlError, type GraphqlClient, unavailable } from './client.ts'
import type { PhoenixObservation } from './insights.ts'
import { CAPABILITY_REGISTRY, type Capability } from './registry.ts'

export interface ToolHandlers {
  allows(tool: Capability): boolean
  capabilities(): Promise<Set<string>>
  executeRegistered(name: string, input: Record<string, unknown>, observation?: PhoenixObservation): Promise<unknown>
  execute(
    name: string,
    input: Record<string, unknown>,
    observation?: PhoenixObservation,
  ): Promise<unknown>
}

export interface ToolAccess {
  channel: Capability['channels'][number]['name']
  environment?: Readonly<Record<string, string | undefined>>
}

export function createToolHandlers(
  client: GraphqlClient,
  { channel, environment = {} }: ToolAccess = { channel: 'manual_stdio' },
  registry: typeof CAPABILITY_REGISTRY = CAPABILITY_REGISTRY,
): ToolHandlers {
  const allows: ToolHandlers['allows'] = (tool) =>
    tool.channels.some(
      (entry) =>
        entry.name === channel && entry.clientFlags.every((flag) => environment[flag] === 'true'),
    )

  const executeRegistered: ToolHandlers['executeRegistered'] = async (name, input, observation) => {
    const tool = registry.find(entry => entry.name === name)
    if (!tool || !allows(tool)) throw new Error('Unknown MCP tool')
    const query = tool.build(input)
      const data = await client.query<Record<string, unknown>>(query.document, query.variables, observation, tool.effect === "write")
      try {
        if (tool.effect === 'write') {
          if (data.command !== 'committed') throw new McpGraphqlError('Command result unknown. Reuse the same commandId and arguments.', 503, 'COMMAND_UNKNOWN')
          const selected = query.read(data.data as Record<string, unknown>)
          return { command: 'committed', data: selected, ...(data.errors ? { errors: data.errors } : {}) }
        }
        return query.read(data)
      } catch (error) {
        if (error instanceof McpGraphqlError) throw error
        if (tool.effect === 'write') return {command: 'committed', errors: [{message: 'Invalid result fields. Retry with the same commandId and a smaller selection.'}]}
        throw unavailable('invalid_response')
      }
  }

  return {
    allows,
    executeRegistered,
    async capabilities() {
      const identity = registry.find(entry => entry.operation === 'Query.authorizedCommunities')
      if (!identity) throw new Error('Missing credential scope query')
      const query = identity.build({selection: 'capabilities'})
      const data = await client.query<Record<string, unknown>>(query.document, query.variables)
      const communities = query.read(data).authorizedCommunities as {capabilities:string[]}[]
      return new Set(communities.flatMap(row => row.capabilities))
    },
    async execute(name, input, observation) {
      const tool = registry.find((entry) => entry.name === name)

      if (!tool || !allows(tool)) {
        throw new Error(`Unknown MCP tool: ${name}`)
      }

      const parsed = tool.wireInput.safeParse(input)
      if (!parsed.success) {
        throw new McpGraphqlError('Invalid tool parameters.', 400, 'INVALID_INPUT')
      }

      return executeRegistered(tool.name, parsed.data, observation)
    },
  }
}
