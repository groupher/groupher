import { iconResourcePath } from './paths.ts'
import { serveIconResource } from './serve.ts'

type Environment = {
  ASSETS: { fetch(request: Request): Promise<Response> }
  ICON_ASSETS: Parameters<typeof serveIconResource>[1]
}

export default {
  async fetch(request: Request, env: Environment): Promise<Response> {
    const { pathname } = new URL(request.url)
    if (iconResourcePath('/icons' + pathname)) {
      return serveIconResource(request, env.ICON_ASSETS)
    }
    return env.ASSETS.fetch(request)
  },
}
