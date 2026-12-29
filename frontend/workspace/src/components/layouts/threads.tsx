'use client'

import { DSB_COVERS, DSB_ROUTE } from '~/const/route'
import useDsbCrumbItems from '~/hooks/useDsbCrumbItems'
import useTrans from '~/hooks/useTrans'
import type { TCrumbConfig } from '~/spec'
import Portal from '~/unit/DsbThread/Portal'
import useSalon, { cn } from '~/unit/DsbThread/salon'

const seg = DSB_ROUTE.THREADS
const CRUMB_CONFIG = {
  title: 'dsb.settings.title',
  seg,
  toSeg: DSB_COVERS.SETTINGS,
  children: [{ title: 'dsb.crumb.thread_manage', seg }],
} satisfies TCrumbConfig

export default function Layout({ children }) {
  const s = useSalon()
  const crumbItems = useDsbCrumbItems(CRUMB_CONFIG)
  const { t } = useTrans()

  return (
    <div className={cn(s.content, 'w-2/5')}>
      <Portal
        title={t('dsb.portal.threads.title')}
        desc={t('dsb.portal.threads.desc')}
        crumbItems={crumbItems}
      />

      {children}
    </div>
  )
}
