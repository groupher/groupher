import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import useSalon, { cn } from '../../salon/battery_bento/security/panel'
import Header from './Header'

type TProps = {
  hovering: boolean
}

const Panel: FC<TProps> = ({ hovering }) => {
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <Icon.GlobeHemisphereWest className={cn(s.nestIcon, hovering && s.nextIconHover)} />

      <Header hovering={hovering} />

      <div className={cn(s.blocks, hovering && 'translate-y-4')}>
        <div className={s.row}>
          <div className={s.brick}>
            <Icon.Lock className={s.icon} />
            <div className={s.title}>https加密</div>
          </div>
          <div className={s.brick}>
            <Icon.Settings className={s.icon} />
            <div className={s.title}>外观自定义</div>
          </div>
        </div>
        <div className={s.row}>
          <div className={s.brick}>
            <Icon.Upload className={s.icon} />
            <div className={s.title}>导入导出</div>
          </div>
          <div className={s.brick}>
            <Icon.Hash className={s.icon} />
            <div className={s.title}>用户标签</div>
          </div>
          <div className={s.brick}>
            <Icon.MagnifyingGlass className={s.icon} />
            <div className={s.title}>SEO</div>
          </div>
        </div>
        <div className={s.row}>
          <div className={cn(s.brick, 'opacity-80')}>
            <Icon.Keyhole className={s.icon} />
            <div className={s.title}>灵活权限</div>
          </div>
          <div className={cn(s.brick, 'opacity-80')}>
            <Icon.CloudCheck className={s.icon} />
            <div className={s.title}>私有部署</div>
          </div>
        </div>
      </div>
    </div>
  )
}

export default Panel
