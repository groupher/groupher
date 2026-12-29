import { createFileRoute } from '@tanstack/react-router'

import { proxySubmissionAsset } from '~/graphql/proxy'

export const Route = createFileRoute('/api/submission-attachments/$')({
  server: {
    handlers: {
      GET: ({ request }) => proxySubmissionAsset(request),
    },
  },
})
