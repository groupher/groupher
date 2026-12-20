import { createFileRoute } from '@tanstack/react-router'

import useAccount from '~/stores/account/hooks'
import ApiTokens from '~/unit/DsbThread/ThirdPart/ApiTokens'

export const Route = createFileRoute('/$community/third-part/api-tokens')({
  component: ApiTokensPage,
})

function ApiTokensPage() {
  const { community } = Route.useParams()
  const { accountScope } = useAccount()
  return accountScope ? (
    <ApiTokens
      key={JSON.stringify([community, accountScope])}
      community={community}
      accountScope={accountScope}
    />
  ) : null
}
