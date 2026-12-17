import { OAuthAuthorizationServer } from '@cloudflare/workers-oauth-provider'

import { registerMcpClient } from '../src/oauth.ts'

function callbackKey(value: string): string {
  const url = new URL(value)
  if (url.protocol === 'http:' && url.hostname === '127.0.0.1') url.port = ''
  return url.href
}

// Bundled only by the offline registration tool.
export default {
  async fetch(request: Request, env: Parameters<OAuthAuthorizationServer['getOAuthApi']>[0]) {
    const resource = new URL(request.url)
    const { name, redirect } = (await request.json()) as { name: string; redirect: string }
    const oauth = new OAuthAuthorizationServer({
      issuer: resource.origin,
      tokenEndpoint: '/oauth/token',
      resources: [resource.href],
    }).getOAuthApi(env)
    const clients = []
    let cursor: string | undefined
    do {
      const page = await oauth.listClients({ cursor })
      clients.push(...page.items)
      cursor = page.cursor
    } while (cursor)
    const conflicts = clients.filter(
      (client) =>
        client.clientName === name ||
        client.redirectUris.some((uri) => callbackKey(uri) === callbackKey(redirect)),
    )
    if (conflicts.length > 0) {
      const [client] = conflicts
      if (
        conflicts.length !== 1 ||
        client.clientName !== name ||
        client.redirectUris.length !== 1 ||
        client.redirectUris[0] !== redirect ||
        client.tokenEndpointAuthMethod !== 'none'
      ) {
        return new Response('Client name or callback conflicts with an existing registration', {
          status: 409,
        })
      }
    } else {
      await registerMcpClient(oauth, name, redirect)
    }
    return new Response(null, { status: 204 })
  },
}
