import * as Icon from '@groupher/icons/site'
import { type FC, memo } from 'react'

import Button from '~/ui/Buttons/Button'

import useSalon from './salon/footer'

const Footer: FC = () => {
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={s.divider} />
      <div className={s.note}>没能解决你的问题？</div>
      <div className={s.bottom}>
        <Button space={5}>
          <Icon.Book className={s.bookIcon} />
          更多文档
        </Button>
        <Button ghost space={5}>
          <Icon.Users className={s.peopleIcon} />
          社区求助
        </Button>
      </div>
    </div>
  )
}

export default memo(Footer)
