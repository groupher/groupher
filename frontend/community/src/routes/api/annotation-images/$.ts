import { createFileRoute } from '@tanstack/react-router'

import { proxySubmissionAsset } from '~/graphql/proxy'

export const Route = createFileRoute('/api/annotation-images/$')({
  server: {
    handlers: {
      GET: ({ request }) => proxySubmissionAsset(request),
    },
  },
})
