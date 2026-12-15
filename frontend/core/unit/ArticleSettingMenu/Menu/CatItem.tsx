import ArrowSVG from '@groupher/icons/site/CaretLeft'
import CategorySVG from '@groupher/icons/site/SquaresFour'
import type { FC } from 'react'

import { toGTDLabelKey } from '~/fmt'
import useTrans from '~/hooks/useTrans'
import useViewingArticle from '~/hooks/useViewingArticle'

import { ICON } from '../constant'
import useSalon, { cn } from './salon'

type TProps = {
  onClick: () => void
}

const CatItem: FC<TProps> = ({ onClick }) => {
  const s = useSalon()
  const { t } = useTrans()

  const { article } = useViewingArticle()

  if (!article) return null

  if (article.cat) {
    const TheIcon = ICON[article.cat]

    return (
      <button type='button' className={s.menuItem} onClick={onClick}>
        <TheIcon />
        {t(toGTDLabelKey(article.cat))}
        <div className='grow' />
        <ArrowSVG className={cn(s.icon, 'rotate-180')} />
      </button>
    )
  }

  return (
    <button type='button' className={s.menuItem} onClick={onClick}>
      <CategorySVG className={cn(s.icon, 'ml-px ')} />
      {t('article.cat')}
      <div className='grow' />
      <ArrowSVG className={cn(s.icon, 'rotate-180')} />
    </button>
  )
}

export default CatItem
