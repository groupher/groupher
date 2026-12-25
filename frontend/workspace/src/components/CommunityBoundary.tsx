import { useSuspenseQuery } from '@tanstack/react-query'
import { useRouter } from '@tanstack/react-router'
import type { TCommunityLocale } from '@workspace/server/locale'
import { type ReactNode, useCallback } from 'react'

import { Q } from '~/query'
import { getAccountScope } from '~/stores/account/accountScope'
import AccountStoreProvider from '~/stores/account/provider'
import type { TInit as TAccountInit } from '~/stores/account/spec'
import CommunityStoreProvider from '~/stores/community/provider'
import LocaleStoreProvider from '~/stores/locale/provider'

import WorkspaceAccountBoundary from './WorkspaceAccountBoundary'

type TProps = {
  children: ReactNode
  community: string
  account: TAccountInit
  locale: TCommunityLocale
}

export default function CommunityBoundary({ children, account, community, locale }: TProps) {
  const { data: communityConfig } = useSuspenseQuery(Q.community.slug(community))
  const router = useRouter()
  const login = account.user?.login
  const admittedAccountScope = login ? (getAccountScope({ login }) ?? undefined) : undefined
  const revalidate = useCallback(() => {
    void router.invalidate()
  }, [router])

  return (
    <LocaleStoreProvider initData={locale}>
      <AccountStoreProvider initData={account}>
        <WorkspaceAccountBoundary
          admittedAccountScope={admittedAccountScope}
          revalidate={revalidate}
        >
          <CommunityStoreProvider initData={communityConfig}>{children}</CommunityStoreProvider>
        </WorkspaceAccountBoundary>
      </AccountStoreProvider>
    </LocaleStoreProvider>
  )
}
