import { readFile } from 'node:fs/promises'

import type { Plugin } from 'vite'

import { LOGO_SPRITE_PATH } from '../logos/sprite-path.ts'

const sprite = new URL('../generated/svg/logos.sprite.svg', import.meta.url)

export function logoAssets({ publishSprite = true } = {}): Plugin {
  return {
    name: 'groupher-logo-assets',
    configureServer(server) {
      server.middlewares.use((request, response, next) => {
        const method = request.method
        if (
          (method !== 'GET' && method !== 'HEAD') ||
          request.url?.split('?')[0] !== LOGO_SPRITE_PATH
        ) {
          return next()
        }
        void readFile(sprite)
          .then((body) => {
            response.setHeader('Content-Type', 'image/svg+xml; charset=utf-8')
            response.setHeader('X-Content-Type-Options', 'nosniff')
            response.end(method === 'HEAD' ? undefined : body)
          })
          .catch(next)
      })
    },
    async generateBundle() {
      if (this.environment.name !== 'client' || !publishSprite) return
      this.emitFile({
        type: 'asset',
        fileName: LOGO_SPRITE_PATH.slice(1),
        source: await readFile(sprite),
      })
    },
  }
}
