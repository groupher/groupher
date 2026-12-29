import type { ReactNode } from 'react'

import useTrans from '~/hooks/useTrans'
import Portal from '~/unit/DsbThread/Portal'
import useSalon from '~/unit/DsbThread/Widgets/salon'

export default function Layout({ children }: { children: ReactNode }) {
  const s = useSalon()
  const { t } = useTrans()

  return (
    <div className={s.wrapper}>
      <Portal title={t('dsb.portal.widgets.title')} desc={t('dsb.portal.widgets.desc')} />
      {children}
    </div>
  )
}
