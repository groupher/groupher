import ArchSVG from '@groupher/icons/artwork/Arch'
import RotateSVG from '@groupher/icons/site/ArrowClockwise'
import ShadowSVG from '@groupher/icons/site/DropHalfBottom'
import LightSVG from '@groupher/icons/site/Flashlight'
import RatioSVG from '@groupher/icons/site/FrameCorners'
import SizeSVG from '@groupher/icons/site/Resize'
import BlocksSVG from '@groupher/icons/site/SquaresFour'

import useSalon from '../../../../salon/articles_intro_tabs/changelog_tab/changelog_demo/editor_preview/toolbox'

export default function Toolbox() {
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={s.item}>
        <RotateSVG className={s.icon} />
        <div className={s.title}>旋转</div>
      </div>
      <div className={s.item}>
        <ArchSVG className={s.icon} />
        <div className={s.title}>弧度</div>
      </div>
      <div className={s.item}>
        <ShadowSVG className={s.icon} />
        <div className={s.title}>阴影</div>
      </div>
      <div className={s.item}>
        <BlocksSVG className={s.icon} />
        <div className={s.title}>位置</div>
      </div>
      <div className={s.item}>
        <SizeSVG className={s.icon} />
        <div className={s.title}>大小</div>
      </div>
      <div className={s.item}>
        <LightSVG className={s.icon} />
        <div className={s.title}>灯光</div>
      </div>
      <div className={s.item}>
        <RatioSVG className={s.icon} />
        <div className={s.title}>比例</div>
      </div>
      <div className={s.item}>
        <div className={s.colorBall} />
        <div className={s.title}>背景</div>
      </div>
    </div>
  )
}
