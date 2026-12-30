import { createFileRoute } from '@tanstack/react-router'

import { proxyDocExport } from '~/graphql/proxy'

export const Route = createFileRoute('/api/docs/export/download')({
  server: {
    handlers: {
      POST: ({ request }) => proxyDocExport(request),
    },
  },
})
