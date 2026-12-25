import { AUTH_ERROR } from '@groupher/contracts/auth'
import { iconResourcePath, proxyIconResource } from '@groupher/icons/distribution'
import { createStartHandler, defaultStreamHandler } from '@tanstack/react-start/server'
import { createServerEntry } from '@tanstack/react-start/server-entry'
import { env } from 'cloudflare:workers'

import { canonicalWorkspaceResponse } from './server/workspace-host'
import { readGraphQLErrorCode } from './utils/graphql-error'

const render = createStartHandler(async (context) => {
  const result = await defaultStreamHandler(context)
  const response = result instanceof Response ? result : result.response
  if (response.status !== 500) return result

  // The recovery boundary is a usable HTML shell. Only a missing access token
  // with a signed-in hint can trigger the client-side refresh.
  const failures = context.router.state.matches.filter((match) => match.status === 'error')
  if (
    failures.length !== 1 ||
    !(failures[0].error instanceof Error) ||
    readGraphQLErrorCode(failures[0].error) !== AUTH_ERROR.TOKEN_MISSING
  )
    return result

  const recovery = new Response(response.body, { status: 200, headers: response.headers })
  return result instanceof Response ? recovery : { ...result, response: recovery }
})

const fetch: typeof render = async (request, options) => {
  const canonical = canonicalWorkspaceResponse(request)
  if (canonical) return canonical

  if (import.meta.env.PROD && iconResourcePath(new URL(request.url).pathname)) {
    const response = await proxyIconResource(request)
    if (response) return response
  }
  if (
    import.meta.env.PROD &&
    env.WORKSPACE_ASSETS &&
    (request.method === 'GET' || request.method === 'HEAD') &&
    /\.[^/]+$/.test(new URL(request.url).pathname)
  ) {
    const asset = await env.WORKSPACE_ASSETS.fetch(request)
    if (asset.status !== 404) return asset
  }
  return render(request, options)
}

export default createServerEntry({ fetch })
