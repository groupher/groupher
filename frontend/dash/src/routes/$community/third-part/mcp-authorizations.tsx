import { createFileRoute } from '@tanstack/react-router'

import useAccount from '~/stores/account/hooks'
import McpTokens from '~/unit/DsbThread/ThirdPart/Mcp'

export const Route = createFileRoute('/$community/third-part/mcp-authorizations')({
  component: McpPage,
})

function McpPage() {
  const { community } = Route.useParams()
  const { accountScope } = useAccount()
  return accountScope ? (
    <McpTokens
      key={JSON.stringify([community, accountScope])}
      community={community}
      accountScope={accountScope}
    />
  ) : null
}
