import { createFileRoute } from '@tanstack/react-router'

import { proxyDocAsset } from '~/graphql/proxy'

export const Route = createFileRoute('/api/docs/assets/$assetPublicRef')({
  server: {
    handlers: {
      GET: ({ request }) => proxyDocAsset(request),
    },
  },
})
