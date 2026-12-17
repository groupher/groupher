export interface McpConfig {
  endpoint: string
  token: string
}

export function loadConfig(env: NodeJS.ProcessEnv = process.env): McpConfig {
  const endpoint = env.GROUPHER_ENDPOINT?.trim()
  const token = env.GROUPHER_MCP_TOKEN?.trim()

  if (!endpoint) {
    throw new Error('GROUPHER_ENDPOINT is required')
  }

  if (!token) {
    throw new Error('GROUPHER_MCP_TOKEN is required')
  }

  const url = new URL(endpoint)

  if (!url.pathname.endsWith('/mcp/graphql')) {
    url.pathname = `${url.pathname.replace(/\/+$/, '')}/mcp/graphql`
  }

  return { endpoint: url.toString(), token }
}
