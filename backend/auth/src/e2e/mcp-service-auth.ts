import { serve } from '@hono/node-server'

import { createApp } from '../app'

// The OAuth runner performs many exchanges as one client in a single window.
const app = createApp({
  serviceTokenRateLimiter: {
    async limit() {
      return { success: true }
    },
  },
})
const server = serve({ fetch: app.fetch, hostname: '127.0.0.1', port: 0 }, ({ port }) => {
  process.send?.({ port })
})

process.once('disconnect', () => server.close())
