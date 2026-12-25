import { createFileRoute } from '@tanstack/react-router'
import { proxyImportRequest } from '@workspace/server/import'

import { readPhoenixTokenCookie } from '~/app/phoenix-token'

export const Route = createFileRoute('/api/docs/import/previews/$previewRef/apply')({
  server: {
    handlers: {
      POST: ({ request }) => {
        const backendToken = readPhoenixTokenCookie(request)
        if (!backendToken) return Response.json({ ok: false }, { status: 401 })
        return proxyImportRequest(request, { backendToken })
      },
    },
  },
})
