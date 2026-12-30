import { useMemo } from 'react'

import useArticle from '~/stores/article/hooks'
import useCommunity from '~/stores/community/hooks'
import StaticBody from '~/unit/DsbThread/CMS/Docs/Editor/Article/Body/StaticBody'

import { useDocCollection } from '../collection'
import { parseDocValue } from './helper'
import useSalon from './salon/body'

export default function Body() {
  const { doc } = useArticle()
  const { slug: community } = useCommunity()
  const { selected } = useDocCollection()
  const s = useSalon()

  const value = useMemo(() => {
    const fallback = doc?.body?.markdown || doc?.digest || ''
    return parseDocValue(doc?.body?.json, fallback)
  }, [doc])

  if (!doc) return null

  return (
    <div className={s.wrapper}>
      <StaticBody
        value={value}
        imageScope={
          doc.id
            ? { source: 'public', articleId: doc.id, community, collectionId: selected.id }
            : undefined
        }
      />
    </div>
  )
}
