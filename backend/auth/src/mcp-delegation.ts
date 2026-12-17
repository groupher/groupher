/**
 * Validates the OAuth Worker's short-lived authorization proof before Auth issues
 * a Phoenix-scoped MCP service token.
 *
 * Verified OAuth consent -> signed proof -> Auth delegation
 */
import { importJWK, jwtVerify, type JWK } from 'jose'

export const MCP_DELEGATION_GRANT = 'urn:ietf:params:oauth:grant-type:token-exchange'
export const MCP_DELEGATION_AUDIENCE = 'phoenix:mcp-graphql'
export const MCP_DELEGATION_SCOPE = 'mcp:query'
export const MCP_ISSUE_SCOPE = 'mcp:issue'
export const MCP_LIFECYCLE_SCOPE = 'mcp:lifecycle'

/** Returns the signed grant binding and its expiry for the exchange. */
export async function verifyMcpProof(
  proof: FormDataEntryValue | null,
  environment: Record<string, string | undefined>,
) {
  const issuer = environment.MCP_OAUTH_PROOF_ISSUER
  const publicKey = environment.MCP_OAUTH_PROOF_JWK
  if (!issuer || !publicKey || typeof proof !== 'string') return null

  const key = await importJWK(JSON.parse(publicKey) as JWK, 'ES256')

  try {
    const { payload } = await jwtVerify(proof, key, {
      algorithms: ['ES256'],
      typ: 'groupher-mcp-proof+jwt',
      issuer,
      audience: 'auth:mcp-delegation',
      maxTokenAge: '30s',
      requiredClaims: ['iat', 'exp', 'sub'],
    })
    const { sub, credential_id, authorization_id, client_id, purpose } = payload
    if (
      typeof payload.exp !== 'number' ||
      typeof sub !== 'string' ||
      !/^[A-Za-z0-9_-]{43}$/.test(sub) ||
      typeof authorization_id !== 'string' ||
      !authorization_id ||
      typeof client_id !== 'string' ||
      !client_id
    )
      return null

    if (purpose === 'issue') {
      const { client_name, community } = payload
      if (
        credential_id !== undefined ||
        typeof client_name !== 'string' ||
        !client_name.trim() ||
        (community !== null && (typeof community !== 'string' || !community))
      )
        return null
      return {
        binding: {
          user_subject: sub,
          authorization_id,
          client_id,
          client_name,
          communities: community === null ? [] : [community],
        },
        expiresAt: payload.exp,
        scope: MCP_ISSUE_SCOPE,
      }
    }
    if (
      (purpose !== 'query' && purpose !== 'lifecycle') ||
      typeof credential_id !== 'number' ||
      !Number.isSafeInteger(credential_id) ||
      credential_id <= 0
    )
      return null
    return {
      binding: { user_subject: sub, credential_id, authorization_id, client_id },
      expiresAt: payload.exp,
      scope: purpose === 'lifecycle' ? MCP_LIFECYCLE_SCOPE : MCP_DELEGATION_SCOPE,
    }
  } catch {
    return null
  }
}
