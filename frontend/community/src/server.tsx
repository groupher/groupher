import { iconResourcePath, proxyIconResource } from '@groupher/icons/distribution'
import { createStartHandler, defaultStreamHandler } from '@tanstack/react-start/server'
import { createServerEntry } from '@tanstack/react-start/server-entry'

const render = createStartHandler(defaultStreamHandler)

const fetch: typeof render = async (request, options) => {
  if (import.meta.env.PROD && iconResourcePath(new URL(request.url).pathname)) {
    const response = await proxyIconResource(request)
    if (response) return response
  }
  return render(request, options)
}

export default createServerEntry({ fetch })
