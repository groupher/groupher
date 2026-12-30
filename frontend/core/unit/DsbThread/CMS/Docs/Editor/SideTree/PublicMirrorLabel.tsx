import { useContext, type FC } from 'react'

import useTrans from '~/hooks/useTrans'

import { PublicMirrorContext } from './publicMirrorContext'
import useSalon from './salon/public_mirror_label'

const PublicMirrorLabel: FC<{ articleId?: string | null }> = ({ articleId }) => {
  const s = useSalon()
  const { t } = useTrans()
  const publicIds = useContext(PublicMirrorContext)
  if (!articleId || !publicIds.has(articleId)) return null

  const label = t('dsb.doc.mirrored_public')
  return (
    <span className={s.label} title={label}>
      {label}
    </span>
  )
}

export default PublicMirrorLabel
