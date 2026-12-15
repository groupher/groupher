import * as Logo from '@groupher/icons/logos'
import * as Icon from '@groupher/icons/site'

import useTrans from '~/hooks/useTrans'

import useSalon from '../salon/join_our_community/cards'

export default function Cards() {
  const s = useSalon()
  const { t } = useTrans()

  return (
    <div className={s.wrapper}>
      <div className={s.divider} />
      <div className={s.card}>
        <div className={s.iconBox}>
          <Logo.WeChat className={s.icon} />
        </div>

        <div className={s.title}>{t('landing.join.card.wechat')}</div>
      </div>
      <div className={s.divider} />
      <div className={s.card}>
        <div className={s.iconBox}>
          <Logo.GitHubCompact className={s.icon} />
        </div>

        <div className={s.title}>{t('landing.join.card.github')}</div>
      </div>
      <div className={s.divider} />
      <div className={s.card}>
        <div className={s.iconBox}>
          <Icon.Users className={s.icon} />
        </div>

        <div className={s.title}>{t('landing.join.card.forum')}</div>
      </div>
      <div className={s.divider} />
      <div className={s.card}>
        <div className={s.iconBox}>
          <Icon.Envelope className={s.icon} />
        </div>

        <div className={s.title}>{t('landing.join.card.email')}</div>
      </div>
    </div>
  )
}
