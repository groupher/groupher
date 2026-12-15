import { serveIconResource } from './serve.ts'

type Environment = { ICON_ASSETS: Parameters<typeof serveIconResource>[1] }

export default {
  fetch(request: Request, env: Environment): Promise<Response> {
    return serveIconResource(request, env.ICON_ASSETS)
  },
}
