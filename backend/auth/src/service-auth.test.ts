// @vitest-environment node

import { createHash } from 'node:crypto'

import { exportJWK, generateKeyPair, jwtVerify, SignJWT } from 'jose'
import { beforeAll, describe, expect, it } from 'vitest'

import { issueServiceToken, serviceJwks } from './service-auth'

const secret = 'press-development-secret'
const resource = 'https://api.groupher.com/press'
let environment: Record<string, string>

beforeAll(async () => {
  const { privateKey } = await generateKeyPair('RS256', { extractable: true })
  const signingJwk = { ...(await exportJWK(privateKey)), alg: 'RS256', kid: 'test-key' }
  environment = {
    SERVICE_AUTH_CLIENTS_JSON: JSON.stringify([
      {
        allowedAudiences: ['phoenix:press-api'],
        allowedScopes: ['press:article:read', 'press:site:read'],
        clientId: 'press-development',
        clientRef: 'client_test_press',
        credentialHashes: [`sha256:${createHash('sha256').update(secret).digest('hex')}`],
        serviceName: 'press',
        status: 'active',
      },
    ]),
    SERVICE_AUTH_ISSUER: 'https://auth.groupher.test',
    SERVICE_AUTH_RESOURCES_JSON: JSON.stringify({ [resource]: 'phoenix:press-api' }),
    SERVICE_AUTH_SIGNING_JWK: JSON.stringify(signingJwk),
  }
})

const tokenRequest = (overrides: Record<string, string> = {}) => {
  const body = new URLSearchParams({
    grant_type: 'client_credentials',
    resource,
    scope: 'press:article:read unavailable:scope',
    ...overrides,
  })
  return new Request('https://auth.groupher.test/oauth2/token', {
    body,
    headers: {
      authorization: `Basic ${Buffer.from(`press-development:${secret}`).toString('base64')}`,
      'content-type': 'application/x-www-form-urlencoded',
    },
    method: 'POST',
  })
}

describe('service identity issuer', () => {
  it.each([
    ['workspace', 'import:internal-api', 'docs:import:proxy'],
    ['assets-read-worker', 'phoenix:assets-api', 'assets:origin:read'],
  ])('isolates %s worker credentials from other audiences', async (name, audience, scope) => {
    const target = 'https://api.groupher.test/worker'
    const worker = {
      ...JSON.parse(environment.SERVICE_AUTH_CLIENTS_JSON)[0],
      clientId: name,
      clientRef: name,
      serviceName: name,
      allowedAudiences: [audience],
      allowedScopes: [scope],
    }
    const config = {
      ...environment,
      SERVICE_AUTH_CLIENTS_JSON_WORKERS: JSON.stringify([worker]),
      SERVICE_AUTH_RESOURCES_JSON: JSON.stringify({
        [resource]: 'phoenix:press-api',
        [target]: audience,
      }),
    }
    const request = (url: string) => {
      const req = tokenRequest({ resource: url, scope })
      req.headers.set(
        'authorization',
        'Basic ' + Buffer.from(name + ':' + secret).toString('base64'),
      )
      return req
    }
    await expect(issueServiceToken(request(target), config)).resolves.toMatchObject({ scope })
    await expect(issueServiceToken(request(resource), config)).resolves.toMatchObject({
      error: 'invalid_target',
    })
    await expect(issueServiceToken(tokenRequest(), config)).resolves.toMatchObject({
      scope: 'press:article:read',
    })
  })

  it('rotates the named Import client without changing other service registrations', async () => {
    const importResource = 'https://api.groupher.com/import'
    const importSecret = 'new-import-secret'
    const registration = {
      allowedAudiences: ['phoenix:import-api'],
      allowedScopes: ['import:write'],
      clientId: 'import-production-test',
      clientRef: 'client_import_production_test',
      credentialHashes: [`sha256:${createHash('sha256').update(importSecret).digest('hex')}`],
      serviceName: 'import',
      status: 'active',
    }
    const configured = {
      ...environment,
      SERVICE_AUTH_CLIENTS_JSON: JSON.stringify([
        ...JSON.parse(environment.SERVICE_AUTH_CLIENTS_JSON),
        { ...registration, allowedAudiences: ['unregistered:audience'], credentialHashes: [] },
      ]),
      SERVICE_AUTH_CLIENTS_JSON_IMPORT: JSON.stringify([registration]),
      SERVICE_AUTH_RESOURCES_JSON: JSON.stringify({
        [resource]: 'phoenix:press-api',
        [importResource]: 'phoenix:import-api',
      }),
    }
    const request = tokenRequest({ resource: importResource, scope: 'import:write' })
    request.headers.set(
      'authorization',
      `Basic ${Buffer.from(`${registration.clientId}:${importSecret}`).toString('base64')}`,
    )
    await expect(issueServiceToken(request, configured)).resolves.toMatchObject({
      scope: 'import:write',
      token_type: 'Bearer',
    })
    await expect(issueServiceToken(tokenRequest(), configured)).resolves.toMatchObject({
      scope: 'press:article:read',
      token_type: 'Bearer',
    })
    const denied = tokenRequest({ resource: importResource, scope: 'import:write' })
    denied.headers.set(
      'authorization',
      `Basic ${Buffer.from(`${registration.clientId}:unrecognized-secret`).toString('base64')}`,
    )
    await expect(issueServiceToken(denied, configured)).resolves.toMatchObject({
      error: 'invalid_client',
    })
  })

  it('isolates maintenance capabilities and preserves existing service clients', async () => {
    const maintenanceResource = 'https://api.groupher.com/cms-maintenance'
    const maintenanceEnvironment = {
      ...environment,
      SERVICE_AUTH_RESOURCES_JSON: JSON.stringify({
        [resource]: 'phoenix:press-api',
        [maintenanceResource]: 'phoenix:cms-maintenance',
      }),
      SERVICE_AUTH_CLIENTS_JSON_MAINTENANCE: JSON.stringify(
        ['initialize', 'rebuild'].map((operation) => ({
          allowedAudiences: ['phoenix:cms-maintenance'],
          allowedScopes: [`cms:mentions:${operation}`],
          clientId: `cms-mentions-${operation}`,
          clientRef: `cms-mentions-${operation}`,
          credentialHashes: [`sha256:${createHash('sha256').update(operation).digest('hex')}`],
          serviceName: `cms-mentions-${operation}`,
          status: 'active',
        })),
      ),
    }
    for (const operation of ['initialize', 'rebuild']) {
      const request = tokenRequest({
        resource: maintenanceResource,
        scope: 'cms:mentions:initialize cms:mentions:rebuild',
      })
      request.headers.set(
        'authorization',
        `Basic ${Buffer.from(`cms-mentions-${operation}:${operation}`).toString('base64')}`,
      )
      await expect(issueServiceToken(request, maintenanceEnvironment)).resolves.toMatchObject({
        scope: `cms:mentions:${operation}`,
        token_type: 'Bearer',
      })
      const denied = new Request(request, {
        body: new URLSearchParams({
          grant_type: 'client_credentials',
          resource,
          scope: 'press:article:read',
        }),
      })
      await expect(issueServiceToken(denied, maintenanceEnvironment)).resolves.toMatchObject({
        error: 'invalid_target',
        status: 400,
      })
    }
    await expect(issueServiceToken(tokenRequest(), maintenanceEnvironment)).resolves.toMatchObject({
      scope: 'press:article:read',
      token_type: 'Bearer',
    })
  })

  it('issues an audience-bound token with only granted requested scopes', async () => {
    const result = await issueServiceToken(tokenRequest(), environment)
    expect(result).toMatchObject({
      expires_in: 600,
      scope: 'press:article:read',
      token_type: 'Bearer',
    })
    if (!('access_token' in result)) throw new Error('Expected a service token.')

    const jwks = await serviceJwks(environment)
    const key = await import('jose').then(({ importJWK }) => importJWK(jwks.keys[0], 'RS256'))
    const verified = await jwtVerify(result.access_token, key, {
      audience: 'phoenix:press-api',
      issuer: 'https://auth.groupher.test',
      typ: 'service_access+jwt',
    })
    expect(verified.payload.sub).toBe('service:press')
    expect(verified.payload.scope).toBe('press:article:read')
    expect(verified.protectedHeader.kid).toBe('test-key')
  })

  it('adds separately configured clients without replacing the base registry', async () => {
    const addedClientSecret = 'import-secret'
    const addedEnvironment = {
      ...environment,
      SERVICE_AUTH_CLIENTS_JSON_ADDITIONS: JSON.stringify([
        {
          allowedAudiences: ['phoenix:press-api'],
          allowedScopes: ['press:article:read'],
          clientId: 'import-test-addition',
          clientRef: 'client_test_import',
          credentialHashes: [
            `sha256:${createHash('sha256').update(addedClientSecret).digest('hex')}`,
          ],
          serviceName: 'import',
          status: 'active',
        },
      ]),
    }
    const request = tokenRequest()
    request.headers.set(
      'authorization',
      `Basic ${Buffer.from(`import-test-addition:${addedClientSecret}`).toString('base64')}`,
    )

    await expect(issueServiceToken(request, addedEnvironment)).resolves.toMatchObject({
      scope: 'press:article:read',
      token_type: 'Bearer',
    })
    await expect(issueServiceToken(tokenRequest(), addedEnvironment)).resolves.toMatchObject({
      scope: 'press:article:read',
      token_type: 'Bearer',
    })
  })

  it('merges the extra registry without replacing either existing registry', async () => {
    const extraClientSecret = 'import-cloudflare-secret'
    const extraEnvironment = {
      ...environment,
      SERVICE_AUTH_CLIENTS_JSON_ADDITIONS: JSON.stringify([
        {
          allowedAudiences: ['phoenix:press-api'],
          allowedScopes: ['press:article:read'],
          clientId: 'import-existing',
          clientRef: 'client_test_existing',
          credentialHashes: [
            `sha256:${createHash('sha256').update('existing-secret').digest('hex')}`,
          ],
          serviceName: 'import',
          status: 'active',
        },
      ]),
      SERVICE_AUTH_CLIENTS_JSON_EXTRA: JSON.stringify([
        {
          allowedAudiences: ['phoenix:press-api'],
          allowedScopes: ['press:article:read'],
          clientId: 'import-cloudflare',
          clientRef: 'client_test_cloudflare',
          credentialHashes: [
            `sha256:${createHash('sha256').update(extraClientSecret).digest('hex')}`,
          ],
          serviceName: 'import',
          status: 'active',
        },
      ]),
    }
    const request = tokenRequest()
    request.headers.set(
      'authorization',
      `Basic ${Buffer.from(`import-cloudflare:${extraClientSecret}`).toString('base64')}`,
    )

    await expect(issueServiceToken(request, extraEnvironment)).resolves.toMatchObject({
      scope: 'press:article:read',
      token_type: 'Bearer',
    })
    await expect(
      issueServiceToken(
        tokenRequest({
          scope: 'press:article:read',
        }),
        extraEnvironment,
      ),
    ).resolves.toMatchObject({ scope: 'press:article:read', token_type: 'Bearer' })
  })

  it('rejects a resource outside the client allowlist', async () => {
    await expect(
      issueServiceToken(
        tokenRequest({ resource: 'https://assets.groupher.com/internal' }),
        environment,
      ),
    ).resolves.toMatchObject({ error: 'invalid_target', status: 400 })
  })

  it('rejects an invalid client credential without issuing a token', async () => {
    const request = tokenRequest()
    request.headers.set(
      'authorization',
      `Basic ${Buffer.from('press-development:wrong-secret').toString('base64')}`,
    )
    await expect(issueServiceToken(request, environment)).resolves.toMatchObject({
      error: 'invalid_client',
      status: 401,
    })
  })
})

it('exchanges only a verified MCP proof using its dedicated service registration', async () => {
  const mcpResource = 'https://api.groupher.test/mcp/graphql'
  const mcpAuthorization = 'Basic ' + Buffer.from('mcp-production:' + secret).toString('base64')
  const proofIssuer = 'https://mcp.groupher.test'
  const { privateKey, publicKey } = await generateKeyPair('ES256', { extractable: true })
  const env = {
    ...environment,
    MCP_OAUTH_PROOF_ISSUER: proofIssuer,
    MCP_OAUTH_PROOF_JWK: JSON.stringify(await exportJWK(publicKey)),
    SERVICE_AUTH_RESOURCES_JSON: JSON.stringify({
      ...JSON.parse(environment.SERVICE_AUTH_RESOURCES_JSON),
      [mcpResource]: 'phoenix:mcp-graphql',
    }),
    SERVICE_AUTH_CLIENTS_JSON_MCP: JSON.stringify([
      {
        ...JSON.parse(environment.SERVICE_AUTH_CLIENTS_JSON)[0],
        allowedAudiences: ['phoenix:mcp-graphql'],
        allowedScopes: ['mcp:query'],
        clientId: 'mcp-production',
        clientRef: 'client_test_mcp',
        serviceName: 'mcp',
      },
    ]),
  }
  const proof = (audience: string) =>
    new SignJWT({
      credential_id: 9,
      authorization_id: 'consent-1',
      client_id: 'external-client',
      purpose: 'query',
    })
      .setProtectedHeader({ alg: 'ES256', typ: 'groupher-mcp-proof+jwt' })
      .setIssuer(proofIssuer)
      .setAudience(audience)
      .setSubject('A'.repeat(43))
      .setIssuedAt()
      .setExpirationTime('20s')
      .sign(privateKey)
  const mcpRequest = (fields: Record<string, string>) => {
    const request = tokenRequest({ resource: mcpResource, ...fields })
    request.headers.set('authorization', mcpAuthorization)
    return request
  }
  const exchange = (subjectToken: string) =>
    mcpRequest({
      grant_type: 'urn:ietf:params:oauth:grant-type:token-exchange',
      subject_token_type: 'urn:ietf:params:oauth:token-type:jwt',
      subject_token: subjectToken,
    })

  await expect(issueServiceToken(tokenRequest(), env)).resolves.toMatchObject({
    scope: 'press:article:read',
    token_type: 'Bearer',
  })
  await expect(issueServiceToken(exchange('opaque-oauth-token'), env)).resolves.toMatchObject({
    error: 'invalid_grant',
  })
  await expect(issueServiceToken(exchange(await proof('wrong')), env)).resolves.toMatchObject({
    error: 'invalid_grant',
  })
  await expect(issueServiceToken(mcpRequest({}), env)).resolves.toMatchObject({
    error: 'invalid_grant',
  })
  const result = await issueServiceToken(exchange(await proof('auth:mcp-delegation')), env)
  if ('error' in result) throw new Error(result.error)
  const jwks = await serviceJwks(env)
  const { payload } = await jwtVerify(
    result.access_token,
    async () => {
      const { importJWK } = await import('jose')
      return importJWK(jwks.keys[0], 'RS256')
    },
    { audience: 'phoenix:mcp-graphql' },
  )
  expect(result.expires_in).toBeGreaterThan(0)
  expect(result.expires_in).toBeLessThanOrEqual(20)
  expect(payload).toMatchObject({
    sub: 'service:mcp',
    scope: 'mcp:query',
    mcp_delegation: {
      user_subject: 'A'.repeat(43),
      credential_id: 9,
      authorization_id: 'consent-1',
      client_id: 'external-client',
    },
  })
})
