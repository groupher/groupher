import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { useState } from 'react'

import AccountPostContent from './AccountPostContent'

export type AccountPostProps = { community: string; id: string; accountScope: string }

/** Bound the entire private Article subtree (including Comment queries) to this account's lifetime. */
export default function AccountPost(props: AccountPostProps) {
  const [client] = useState(
    () => new QueryClient({ defaultOptions: { queries: { retry: false } } }),
  )
  return (
    <QueryClientProvider client={client}>
      <AccountPostContent {...props} />
    </QueryClientProvider>
  )
}
