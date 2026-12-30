import { createFileRoute } from '@tanstack/react-router'
import { proxyImportRequest } from '@workspace/server/import'

import { readPhoenixTokenCookie } from '~/app/phoenix-token'

export const Route = createFileRoute('/api/docs/import/archives')({
  server: {
    handlers: {
      POST: async ({ request }) => {
        const backendToken = readPhoenixTokenCookie(request)
        if (!backendToken) {
          return Response.json(
            { errorCode: 'import_forbidden', retryable: false },
            { status: 401, headers: { 'cache-control': 'no-store' } },
          )
        }
        const response = await proxyImportRequest(request, { archive: true, backendToken })
        return new Response(response.body, {
          status: response.status,
          headers: { 'content-type': 'application/json', 'cache-control': 'no-store' },
        })
      },
    },
  },
})
