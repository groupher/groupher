import type { FC } from 'react'

import { ARTICLE_CAT } from '~/const/gtd'
import useNameAlias from '~/hooks/useNameAlias'

import type { TProps as TArticleStatusBadgeProps } from '.'
import useSalon, { StatusGlyph as Icon } from './salon/label'

type TProps = { cat: NonNullable<TArticleStatusBadgeProps['cat']>; smaller: boolean }

const Label: FC<TProps> = ({ cat, smaller }) => {
  const s = useSalon({ smaller })

  const nameAlias = useNameAlias('kanban')

  switch (cat) {
    case ARTICLE_CAT.IDEA: {
      return (
        <div className={s.wrapper}>
          <div className={s.iconBox}>
            <Icon.IDEA className={s.icon} />
          </div>
          <div className={s.text}>{nameAlias[cat.toLowerCase()]?.name}</div>
        </div>
      )
    }

    case ARTICLE_CAT.BUG: {
      return (
        <div className={s.wrapper}>
          <div className={s.iconBox}>
            <Icon.BUG className={s.icon} />
          </div>
          <div className={s.text}>{nameAlias[cat.toLowerCase()]?.name}</div>
        </div>
      )
    }

    case ARTICLE_CAT.QA: {
      return (
        <div className={s.wrapper}>
          <div className={s.iconBox}>
            <Icon.QA className={s.icon} />
          </div>
          <div className={s.text}>{nameAlias[cat.toLowerCase()]?.name}</div>
        </div>
      )
    }

    default:
      return <div className={s.wrapper}>{nameAlias[cat.toLowerCase()]?.name}</div>
  }
}

export default Label
