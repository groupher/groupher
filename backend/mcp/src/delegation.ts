import { importJWK, SignJWT, type JWK } from 'jose'

import { browserSessionCookie } from './browser-grant.ts'
import {
  MCP_REQUEST_ID_HEADER,
  createGraphqlClient,
  mcpRequestId,
  upstream,
  unavailable,
} from './client.ts'
import type { ApprovedGrant, Consent } from './oauth.ts'

interface DelegationOptions {
  issuer: string
  proofKey: JWK
  tokenEndpoint: URL
  phoenixEndpoint: URL
  serviceClientId: string
  serviceClientSecret: string
}

export function createMcpDelegationExchange({
  issuer,
  proofKey,
  tokenEndpoint,
  phoenixEndpoint,
  serviceClientId,
  serviceClientSecret,
}: DelegationOptions) {
  let signingKey: ReturnType<typeof importJWK> | undefined
  const clientAuthentication = btoa(
    `${encodeURIComponent(serviceClientId)}:${encodeURIComponent(serviceClientSecret)}`,
  )

  async function token(
    consent: Consent | ApprovedGrant,
    purpose: 'query' | 'lifecycle' | 'issue',
    requestId: string,
  ) {
    const subjectToken = await new SignJWT({
      ...('credentialId' in consent
        ? { credential_id: Number(consent.credentialId) }
        : { client_name: consent.clientName, community: consent.community }),
      authorization_id: consent.authorizationId,
      client_id: consent.clientId,
      purpose,
    })
      .setProtectedHeader({ alg: 'ES256', typ: 'groupher-mcp-proof+jwt' })
      .setIssuer(issuer)
      .setAudience('auth:mcp-delegation')
      .setSubject(consent.userId)
      .setIssuedAt()
      .setExpirationTime('20s')
      .sign(await (signingKey ??= importJWK(proofKey, 'ES256')))

    const response = await upstream(
      tokenEndpoint,
      {
        method: 'POST',
        headers: {
          Authorization: `Basic ${clientAuthentication}`,
          [MCP_REQUEST_ID_HEADER]: requestId,
        },
        body: new URLSearchParams({
          grant_type: 'urn:ietf:params:oauth:grant-type:token-exchange',
          subject_token_type: 'urn:ietf:params:oauth:token-type:jwt',
          subject_token: subjectToken,
          resource: phoenixEndpoint.href,
        }),
      },
      fetch,
      'Auth delegation',
    )
    if (!response.ok) throw unavailable()
    const result = (await response.json().catch(() => null)) as { access_token?: string } | null
    if (typeof result?.access_token !== 'string' || !result.access_token) throw unavailable()
    return result.access_token
  }

  const lifecycleEndpoint = new URL('/mcp/authorization', phoenixEndpoint)
  return {
    async issue(request: Request, consent: ApprovedGrant) {
      const cookie = browserSessionCookie(request)
      if (!cookie) return null
      const requestId = mcpRequestId(request)
      const accessToken = await token(consent, 'issue', requestId)
      const response = await upstream(new URL('/mcp/authorization/issue', phoenixEndpoint), {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${accessToken}`,
          Cookie: cookie,
          Origin: issuer,
          'X-Groupher-CSRF': '1',
          [MCP_REQUEST_ID_HEADER]: requestId,
        },
      })
      if (response.status === 403 || response.status === 401) return null
      if (!response.ok) throw new Error('MCP issuance unavailable')
      const result = (await response.json()) as { id: string }
      return result.id
    },
    async exchange(consent: Consent, requestId: string = crypto.randomUUID()) {
      const accessToken = await token(consent, 'query', requestId)
      return createGraphqlClient({ endpoint: phoenixEndpoint.href, token: accessToken, requestId })
    },
    async cancel(consent: Consent, requestId: string) {
      const accessToken = await token(consent, 'lifecycle', requestId)
      const response = await upstream(lifecycleEndpoint, {
        method: 'DELETE',
        headers: { Authorization: `Bearer ${accessToken}`, [MCP_REQUEST_ID_HEADER]: requestId },
      })
      if (response.status !== 204 && response.status !== 410) throw unavailable()
    },
    async lifecycle(consent: Consent, requestId: string = crypto.randomUUID()) {
      const accessToken = await token(consent, 'lifecycle', requestId)
      const response = await upstream(lifecycleEndpoint, {
        method: 'POST',
        headers: { Authorization: `Bearer ${accessToken}`, [MCP_REQUEST_ID_HEADER]: requestId },
      })
      if (response.status === 204) return true
      if (response.status === 410) {
        const result = (await response.json()) as { error?: string }
        if (result.error === 'credential_inactive') return false
      }
      throw new Error('MCP authorization status unavailable')
    },
  }
}
