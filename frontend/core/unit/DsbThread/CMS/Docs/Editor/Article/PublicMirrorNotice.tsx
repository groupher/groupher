import { useQuery } from '@tanstack/react-query'
import type { FC } from 'react'

import useTrans from '~/hooks/useTrans'
import { graphqlQueryOptions } from '~/query'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import S from '~/unit/DsbThread/schema/docs'

import useCollectionId from '../collection'
import useSalon from './salon/public_mirror_notice'

type TProps = {
  articleId: string
}

/** Only the loaded, editable article may disclose its current mirror audience. */
const PublicMirrorNotice: FC<TProps> = ({ articleId }) => {
  const s = useSalon()
  const { t } = useTrans()
  const { accountScope } = useAccount()
  const { slug: community } = useCommunity()
  const collectionId = useCollectionId()
  const { data, isError } = useQuery({
    ...graphqlQueryOptions<{
      docsImpact?: { public: boolean; articleIds: string[] } | null
    }>(S.docsImpact, { community, collectionId, articleIds: [articleId] }, { accountScope }),
    enabled: !!accountScope && !!community && !!articleId,
    retry: false,
  })

  const impact = data?.docsImpact
  if (!accountScope || isError || !impact?.public || !impact.articleIds.includes(articleId)) {
    return null
  }

  return (
    <div role='status' className={s.label}>
      {t('dsb.doc.mirrored_public')}
    </div>
  )
}

export default PublicMirrorNotice
