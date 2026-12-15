import * as Logo from '@groupher/icons/logos'
import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import useSalon, { cn } from '../../salon/battery_bento/rich_content/tool_box'

type TProps = {
  hovering: boolean
}

const ToolBox: FC<TProps> = ({ hovering }) => {
  const s = useSalon()

  return (
    <div className={cn(s.wrapper, hovering && s.hover)}>
      <div className={s.item}>
        <div className={s.iconBox}>
          <Icon.TextH className={s.icon} />
        </div>
        标题
      </div>
      <div className={s.item}>
        <div className={s.iconBox}>
          <Icon.Image className={s.icon} />
        </div>
        图片
      </div>
      <div className={s.item}>
        <div className={s.iconBox}>
          <Icon.Code className={s.icon} />
        </div>
        代码块
      </div>
      <div className={s.item}>
        <div className={s.iconBox}>
          <Logo.BiliBili className={s.icon} />
        </div>
        视频
      </div>
    </div>
  )
}

export default ToolBox
