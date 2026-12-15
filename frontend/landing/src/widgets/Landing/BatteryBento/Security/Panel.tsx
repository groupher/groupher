import CloudSVG from '@groupher/icons/site/CloudCheck'
import NestlSVG from '@groupher/icons/site/GlobeHemisphereWest'
import HashSVG from '@groupher/icons/site/Hash'
import AuthSVG from '@groupher/icons/site/Keyhole'
import LockSVG from '@groupher/icons/site/Lock'
import SearchSVG from '@groupher/icons/site/MagnifyingGlass'
import SettingSVG from '@groupher/icons/site/Settings'
import UploadSVG from '@groupher/icons/site/Upload'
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
      <NestlSVG className={cn(s.nestIcon, hovering && s.nextIconHover)} />

      <Header hovering={hovering} />

      <div className={cn(s.blocks, hovering && 'translate-y-4')}>
        <div className={s.row}>
          <div className={s.brick}>
            <LockSVG className={s.icon} />
            <div className={s.title}>https加密</div>
          </div>
          <div className={s.brick}>
            <SettingSVG className={s.icon} />
            <div className={s.title}>外观自定义</div>
          </div>
        </div>
        <div className={s.row}>
          <div className={s.brick}>
            <UploadSVG className={s.icon} />
            <div className={s.title}>导入导出</div>
          </div>
          <div className={s.brick}>
            <HashSVG className={s.icon} />
            <div className={s.title}>用户标签</div>
          </div>
          <div className={s.brick}>
            <SearchSVG className={s.icon} />
            <div className={s.title}>SEO</div>
          </div>
        </div>
        <div className={s.row}>
          <div className={cn(s.brick, 'opacity-80')}>
            <AuthSVG className={s.icon} />
            <div className={s.title}>灵活权限</div>
          </div>
          <div className={cn(s.brick, 'opacity-80')}>
            <CloudSVG className={s.icon} />
            <div className={s.title}>私有部署</div>
          </div>
        </div>
      </div>
    </div>
  )
}

export default Panel
