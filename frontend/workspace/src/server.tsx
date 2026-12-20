import { iconResourcePath, proxyIconResource } from '@groupher/icons/distribution'
import { createStartHandler, defaultStreamHandler } from '@tanstack/react-start/server'
import { createServerEntry } from '@tanstack/react-start/server-entry'
import { env } from 'cloudflare:workers'

import { canonicalWorkspaceResponse } from './server/workspace-host'

const render = createStartHandler(defaultStreamHandler)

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
