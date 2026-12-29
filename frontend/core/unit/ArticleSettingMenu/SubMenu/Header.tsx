import * as Icon from '@groupher/icons/site'
import type { FC, ReactNode } from 'react'

import TagNode from '~/ui/TagNode'

import { SUB_MENU } from '../constant'
import type { TSubMenu } from '../spec'
import useSalon from './salon/header'

type TProps = {
  type: TSubMenu
}

const Header: FC<TProps> = ({ type }) => {
  const s = useSalon()

  let Content: ReactNode = null
  let showDivider = true

  switch (type) {
    case SUB_MENU.EDIT: {
      Content = (
        <>
          <Icon.Edit className={s.icon} />
          修改标题
          <div className='grow' />
          <Icon.Info className={s.questionIcon} />
        </>
      )
      showDivider = false

      break
    }

    case SUB_MENU.BODY: {
      Content = (
        <>
          <Icon.Edit className={s.icon} />
          编辑正文
          <div className='grow' />
          <Icon.Info className={s.questionIcon} />
        </>
      )
      showDivider = false
      break
    }

    case SUB_MENU.CATEGORY: {
      Content = (
        <>
          <Icon.SquaresFour className={s.icon} />
          设置分类
          <div className='grow' />
          <Icon.Info className={s.questionIcon} />
        </>
      )

      break
    }

    case SUB_MENU.SLUG: {
      Content = (
        <>
          <Icon.LinkSimple className={s.icon} />
          设置路径 (Slug)
          <div className='grow' />
          <Icon.Info className={s.questionIcon} />
        </>
      )
      showDivider = false

      break
    }

    case SUB_MENU.TAGS: {
      Content = (
        <>
          <TagNode hashSize={3.5} hashRight={0.5} />
          设置标签
          <div className='grow' />
          <Icon.Info className={s.questionIcon} />
        </>
      )
      break
    }

    case SUB_MENU.HISTORY: {
      Content = (
        <>
          <Icon.Edit className={s.icon} />
          历史记录
          <div className='grow' />
        </>
      )
      break
    }

    default: {
      Content = (
        <>
          <div>??</div>
          <div className='grow' />
          <Icon.Info className={s.questionIcon} />
        </>
      )
    }
  }

  return (
    <>
      <div className={s.inner}>{Content}</div>
      {showDivider && <div className={s.divider} />}
    </>
  )
}

export default Header
