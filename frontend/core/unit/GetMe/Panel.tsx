import * as Logo from '@groupher/icons/logos'
import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import useSalon from './salon/panel'

const Panel: FC = () => {
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={s.appStoreBar}>
        <Logo.GooglePlayBadge className={s.storeIcon} />
      </div>

      <div className={s.appStoreBar}>
        <Logo.AppStoreBadge className={s.storeIcon} />
      </div>

      <div className={s.divider} />

      <div className={s.menuBar}>
        <div className={s.iconBox}>
          <Logo.ChromeWebStore className={s.icon} />
        </div>
        <div className={s.info}>
          <div className={s.platform}>Chrome 应用商店</div>
          <h3 className={s.title}>Groupher</h3>
        </div>
        <div className='grow' />
        <Icon.ArrowUpRight className={s.linkIcon} />
      </div>

      <div className={s.menuBar}>
        <div className={s.iconBox}>
          <Logo.Firefox className={s.icon} />
        </div>
        <div className={s.info}>
          <div className={s.platform}>火狐插件市场</div>
          <h3 className={s.title}>Groupher</h3>
        </div>
        <div className='grow' />
        <Icon.ArrowUpRight className={s.linkIcon} />
      </div>

      <div className={s.menuBar}>
        <div className={s.iconBox}>
          <Logo.GitHub className={s.icon} />
        </div>
        <div className={s.info}>
          <div className={s.platform}>Github</div>
          <h3 className={s.title}>Groupher</h3>
        </div>
        <div className='grow' />
        <Icon.ArrowUpRight className={s.linkIcon} />
      </div>
    </div>
  )
}

export default Panel
