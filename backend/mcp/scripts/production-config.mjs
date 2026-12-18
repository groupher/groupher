import { fileURLToPath } from 'node:url'

const required = (key) => {
  const value = process.env[key]
  if (!value || value !== value.trim()) throw new Error(`Missing or invalid ${key}`)
  return value
}

function endpoint(key, pathname) {
  const value = URL.parse(required(key))
  if (
    !value ||
    value.protocol !== 'https:' ||
    value.hostname === 'localhost' ||
    value.hostname.endsWith('.localhost') ||
    value.hostname.startsWith('127.') ||
    value.hostname === '[::1]' ||
    value.href !== value.origin + pathname
  ) {
    throw new Error(`${key} must be a production HTTPS URL ending in ${pathname}`)
  }
  return value
}

const resource = endpoint('MCP_RESOURCE', '/')
const login = endpoint('MCP_AUTH_SIGN_IN_URL', '/api/auth/signin')
const browser = endpoint('PHOENIX_BROWSER_GRAPHQL', '/graphql')
const graphql = endpoint('PHOENIX_MCP_GRAPHQL', '/mcp/graphql')
const token = endpoint('SERVICE_AUTH_TOKEN_ENDPOINT', '/oauth2/token')
if (
  resource.origin === login.origin ||
  graphql.origin !== browser.origin ||
  token.origin !== login.origin
) {
  throw new Error('MCP, Auth and Phoenix endpoint origins do not match the deployment contract')
}
const kvId = required('MCP_OAUTH_KV_ID')
if (!/^[0-9a-f]{32}$/.test(kvId) || kvId === '63629bc5d1124f7ba9565871beb713607') {
  throw new Error('MCP_OAUTH_KV_ID must identify a dedicated production namespace')
}
const diagnostic = process.env.MCP_INSIGHTS_ENDPOINT
  ? endpoint('MCP_INSIGHTS_ENDPOINT', new URL(process.env.MCP_INSIGHTS_ENDPOINT).pathname)
  : new URL('/internal/monitor/mcp-calls', graphql)
const jwks = new URL('/.well-known/jwks.json', login)
const insights = process.env.MCP_INSIGHTS_ENABLED ?? 'false'
const feedback = process.env.MCP_INSIGHTS_FEEDBACK_ENABLED ?? 'false'
const mcpRelease = process.env.MCP_RELEASE
if (!['true', 'false'].includes(insights))
  throw new Error('MCP_INSIGHTS_ENABLED must be true or false')
if (!['true', 'false'].includes(feedback) || (feedback === 'true' && insights !== 'true')) {
  throw new Error('MCP_INSIGHTS_FEEDBACK_ENABLED must be true or false and requires Insights')
}
if (mcpRelease !== undefined && !/^[A-Za-z0-9_.-]{1,100}$/.test(mcpRelease)) {
  throw new Error('MCP_RELEASE must be a release identifier of 1–100 characters')
}

const configuration = {
  name: 'groupher-mcp',
  main: fileURLToPath(new URL('../src/worker.ts', import.meta.url)),
  compatibility_date: '2026-11-25',
  workers_dev: false,
  preview_urls: false,
  durable_objects: { bindings: [{ name: 'MCP_TOKENS', class_name: 'McpTokens' }] },
  migrations: [{ tag: 'v1', new_sqlite_classes: ['McpTokens'] }],
  kv_namespaces: [{ binding: 'OAUTH_KV', id: kvId }],
  vars: {
    MCP_RESOURCE: resource.origin,
    MCP_AUTH_SIGN_IN_URL: login.href,
    PHOENIX_BROWSER_GRAPHQL: browser.href,
    PHOENIX_MCP_GRAPHQL: graphql.href,
    SERVICE_AUTH_TOKEN_ENDPOINT: token.href,
    SERVICE_AUTH_ISSUER: login.origin,
    SERVICE_AUTH_JWKS_URL: jwks.href,
    MCP_INSIGHTS_ENDPOINT: diagnostic.href,
    SERVICE_AUTH_CLIENT_ID: required('SERVICE_AUTH_CLIENT_ID'),
    MCP_INSIGHTS_ENABLED: insights,
    MCP_INSIGHTS_FEEDBACK_ENABLED: feedback,
    ...(mcpRelease && { MCP_RELEASE: mcpRelease }),
  },
}

process.stdout.write(JSON.stringify(configuration, null, 2) + '\n')
