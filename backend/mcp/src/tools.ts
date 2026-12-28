import { type GraphqlClient, unavailable } from './client.ts'
import type { PhoenixObservation } from './insights.ts'
import { CAPABILITY_REGISTRY } from './registry.ts'

export interface ToolHandlers {
  execute(
    name: string,
    input: Record<string, unknown>,
    observation?: PhoenixObservation,
  ): Promise<unknown>
}

export function createToolHandlers(client: GraphqlClient): ToolHandlers {
  return {
    async execute(name, input, observation) {
      const tool = CAPABILITY_REGISTRY.find((entry) => entry.name === name)

      if (!tool) {
        throw new Error(`Unknown MCP tool: ${name}`)
      }

      const data = await client.query<Record<string, unknown>>(
        tool.document,
        tool.variables(input),
        observation,
      )

      if (!tool.resultSchema.safeParse(data).success) throw unavailable('invalid_response')

      return tool.mapResult ? tool.mapResult(data) : data
    },
  }
}
