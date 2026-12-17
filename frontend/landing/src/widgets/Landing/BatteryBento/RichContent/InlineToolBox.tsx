import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import useSalon, { cn } from '../../salon/battery_bento/rich_content/inline_tool_box'

type TProps = {
  hovering: boolean
}

const InlineToolBox: FC<TProps> = ({ hovering }) => {
  const s = useSalon()

  return (
    <div className={cn(s.wrapper, hovering && s.hover)}>
      <div className={s.item}>
        <Icon.TextB className={s.icon} />
      </div>

      <div className={s.item}>
        <Icon.TextStrikethrough className={s.icon} />
      </div>

      <div className={s.item}>
        <Icon.Link className={s.icon} />
      </div>

      <div className={cn(s.item, s.itemActive)}>
        <Icon.Highlighter className={cn(s.icon, s.iconActive)} />
      </div>
    </div>
  )
}

export default InlineToolBox
