import ArchSVG from '@groupher/icons/artwork/Arch'
import * as Icon from '@groupher/icons/site'

import useSalon from '../../../../salon/articles_intro_tabs/changelog_tab/changelog_demo/editor_preview/toolbox'

export default function Toolbox() {
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={s.item}>
        <Icon.ArrowClockwise className={s.icon} />
        <div className={s.title}>旋转</div>
      </div>
      <div className={s.item}>
        <ArchSVG className={s.icon} />
        <div className={s.title}>弧度</div>
      </div>
      <div className={s.item}>
        <Icon.DropHalfBottom className={s.icon} />
        <div className={s.title}>阴影</div>
      </div>
      <div className={s.item}>
        <Icon.SquaresFour className={s.icon} />
        <div className={s.title}>位置</div>
      </div>
      <div className={s.item}>
        <Icon.Resize className={s.icon} />
        <div className={s.title}>大小</div>
      </div>
      <div className={s.item}>
        <Icon.Flashlight className={s.icon} />
        <div className={s.title}>灯光</div>
      </div>
      <div className={s.item}>
        <Icon.FrameCorners className={s.icon} />
        <div className={s.title}>比例</div>
      </div>
      <div className={s.item}>
        <div className={s.colorBall} />
        <div className={s.title}>背景</div>
      </div>
    </div>
  )
}
