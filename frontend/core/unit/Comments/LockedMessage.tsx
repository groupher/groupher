import * as Icon from '@groupher/icons/site'

import useTrans from '~/hooks/useTrans'

import useSalon from './salon/locked_message'

export default function LockedMessage() {
  const s = useSalon()
  const { t } = useTrans()

  return (
    <div className={s.wrapper}>
      <Icon.Lock className={s.lockIcon} />
      <div className={s.msg}>{t('comment.locked.message')}</div>
    </div>
  )
}
