import * as Logo from '@groupher/icons/logos'
import * as Icon from '@groupher/icons/site'

import useLogic from '../useLogic'
import useSalon, { cn } from './salon/pined_tree'

export default function PinedTree() {
  const s = useSalon()
  const { back2Layout, gotoFAQDetailLayout } = useLogic()

  return (
    <div className={s.wrapper}>
      <button type='button' className={s.item} onClick={() => back2Layout()}>
        <div className={s.iconBox}>
          <div className={cn(s.cover, s.grayBg)} />
          <Icon.Book className={s.bookIcon} />
        </div>
        <h3 className={s.title}>全部文档</h3>
      </button>
      <button type='button' className={s.item} onClick={() => gotoFAQDetailLayout()}>
        <div className={s.iconBox}>
          <div className={cn(s.cover, s.purpleBg)} />
          <Icon.Question className={s.normalIcon} />
        </div>
        <h3 className={s.title}>常见问题</h3>
      </button>
      <button type='button' className={s.item} onClick={() => gotoFAQDetailLayout()}>
        <div className={s.iconBox}>
          <div className={cn(s.cover, s.blackBg)} />
          <Logo.GitHub className={s.normalIcon} />
        </div>
        <h3 className={s.title}>Github</h3>
      </button>
    </div>
  )
}
