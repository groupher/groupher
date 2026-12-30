import { useQuery } from '@tanstack/react-query'
import { useNavigate } from '@tanstack/react-router'

import type { DocCoverQuery } from '~/graphql/generated/graphql'
import { graphqlQueryOptions } from '~/query'
import type { TDocCoverLayout, TDocFAQLayout, TDocFaq } from '~/spec'
import useAccount from '~/stores/account/hooks'
import { useArticleUI } from '~/stores/article/hooks'
import useCommunity from '~/stores/community/hooks'
import useDsb from '~/stores/dsb/hooks'
import { DOC_COVER_VIEW } from '~/unit/DocCovers/constant'
import S from '~/unit/DocCovers/schema'
import type { TDocCovers } from '~/unit/DocCovers/spec'

import { useDocCollection } from './collection'
import { collectionCover } from './cover'
import { collectionHref } from './helper'

type TRet = {
  isFAQArticleLayout: boolean
  layout: TDocCoverLayout
  faqLayout: TDocFAQLayout
  gotoDetailLayout: () => void
  gotoFAQDetailLayout: () => void
  back2Layout: () => void
  docFaq: TDocFaq
  docCoversData: TDocCovers
}

/** Exposes logic state and actions through the shared React hook boundary. */
export default function useLogic(): TRet {
  const dashboard = useDsb()
  const article$ = useArticleUI()
  const { slug: community } = useCommunity()
  const { selected } = useDocCollection()
  const collectionId = selected.id
  const navigate = useNavigate()
  const { accountScope } = useAccount()
  const query = useQuery({
    ...graphqlQueryOptions<DocCoverQuery>(
      S.docCover,
      { community, collectionId, view: DOC_COVER_VIEW.PUBLIC },
      accountScope ? { accountScope } : { publicOnly: true },
    ),
    staleTime: 0,
    gcTime: 0,
    refetchOnMount: 'always',
    retry: false,
  })
  const cover = query.isError || query.isFetching ? undefined : query.data?.docCover
  const docCoversData = collectionCover(cover, selected.slug)

  const gotoDetailLayout = (): void => {
    article$.commit({ isFAQArticleLayout: false })
  }

  const gotoFAQDetailLayout = (): void => {
    article$.commit({ isFAQArticleLayout: true })
  }

  const back2Layout = (): void => {
    void navigate({ to: collectionHref(`/${community}/doc`, selected.slug) as never })
  }

  return {
    isFAQArticleLayout: Boolean(article$.isFAQArticleLayout),
    layout: dashboard.docCoverLayout,
    faqLayout: dashboard.docFaqLayout,
    docFaq: dashboard.docFaq,
    docCoversData,
    gotoDetailLayout,
    gotoFAQDetailLayout,
    back2Layout,
  }
}
