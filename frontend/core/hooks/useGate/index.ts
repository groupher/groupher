'use client'

import type { TGateAction } from '@groupher/contracts/gate'
import { useQuery } from '@tanstack/react-query'
import { useCallback, useMemo } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import { viewerQueryKeys } from '~/query/key'
import { currentCommunityGateFacts, currentGlobalPassport } from '~/schemas/pages/passport'
import useAccount from '~/stores/account/hooks'

import { granted, type TGateContext, type TGlobalFacts, type TCommunityFacts } from './facts'
export type {
  TGateContext,
  TGlobalGateContext,
  TCommunityGateContext,
  TArticleGateContext,
} from './facts'

type TUseGateOptions = { community?: { slug: string; ref: string } }

/** Reads server-owned Passport facts for conservative, early UI admission decisions. */
export default function useGate(options: TUseGateOptions = {}) {
  const { isLogin, accountScope } = useAccount()
  const globalPassport = useQuery({
    queryKey: viewerQueryKeys.globalPassport(accountScope || 'anonymous'),
    queryFn: async ({ signal }) =>
      (
        await browserGraphQLRequest(
          currentGlobalPassport,
          {},
          {
            signal,
            accountScope: accountScope ?? undefined,
          },
        )
      ).currentGlobalPassport,
    enabled: isLogin && !!accountScope,
    staleTime: 30_000,
  })
  const currentAdmin = useQuery({
    queryKey: viewerQueryKeys.communityGateFacts(
      accountScope || 'anonymous',
      options.community?.slug || '',
    ),
    queryFn: async ({ signal }) =>
      (
        await browserGraphQLRequest(
          currentCommunityGateFacts,
          { communityRef: options.community?.ref ?? '' },
          { signal, accountScope: accountScope ?? undefined },
        )
      ).currentCommunityAdmin,
    enabled: isLogin && !!accountScope && !!options.community?.slug && !!options.community.ref,
    staleTime: 30_000,
  })
  const global: TGlobalFacts | undefined = globalPassport.data
    ? {
        isRoot: globalPassport.data.isRoot,
        permissions: globalPassport.data.permissions,
      }
    : undefined
  const community: TCommunityFacts | null =
    currentAdmin.data != null
      ? {
          isLord: currentAdmin.data.isLord,
          permissions: currentAdmin.data.permissions,
        }
      : null
  const can = useCallback(
    (action: TGateAction, context: TGateContext = {}): boolean =>
      isLogin &&
      (context.scope !== 'community' || context.community === options.community?.slug) &&
      granted(global, community, action, context),
    [community, global, isLogin, options.community?.slug],
  )

  const loading =
    isLogin && (globalPassport.isPending || (!!options.community?.ref && currentAdmin.isPending))
  const error = globalPassport.error || currentAdmin.error
  const isMember = community !== null

  return useMemo(
    () => ({
      can,
      isLogin,
      loading,
      error,
      isRoot: global?.isRoot === true,
      isLord: community?.isLord === true,
      isMember,
    }),
    [can, isLogin, loading, error, global?.isRoot, community?.isLord, isMember],
  )
}
