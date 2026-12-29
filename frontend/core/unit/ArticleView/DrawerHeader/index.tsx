import * as Icon from '@groupher/icons/site'
import { lazy, Suspense } from 'react'

import ArticleSettingMenu from '~/unit/ArticleSettingMenu'

import ArticleNavi from './ArticleNavi'
import useSalon, { cn } from './salon'

const Share = lazy(() => import('~/unit/Share'))

export default function DrawerHeader() {
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <button type='button' className={s.backBtn} onClick={() => window.history.back()}>
        <Icon.ArrowLeft className={s.icon} />
      </button>
      <div className='ml-1' />
      <ArticleNavi />
      <div className='grow' />
      <Suspense fallback={null}>
        <Share modalOffset='53%' />
      </Suspense>
      <div className={s.divider} />
      <div className={s.iconBoxRed}>
        <Icon.Warning className={cn(s.iconRed, 'size-4')} />
      </div>
      <ArticleSettingMenu left={1} />
    </div>
  )
}
