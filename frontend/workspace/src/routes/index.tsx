import { createFileRoute, redirect } from '@tanstack/react-router'
import { loadDefaultCommunity } from '@workspace/server/default-community'
import { validateCommunitySearch } from '@workspace/utils/route-search'

export const Route = createFileRoute('/')({
  beforeLoad: async ({ location }) => {
    const community = await loadDefaultCommunity()
    throw redirect({
      to: '/$community/',
      params: { community },
      search: validateCommunitySearch(location.search as Record<string, unknown>),
      hash: location.hash,
    })
  },
})
