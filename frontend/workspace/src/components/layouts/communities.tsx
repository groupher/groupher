'use client'

import useTrans from '~/hooks/useTrans'
import Portal from '~/unit/DsbThread/Portal'
import useSalon, { cn } from '~/unit/DsbThread/salon'

const DashboardPostPage = ({ children }) => {
  const s = useSalon()
  const { t } = useTrans()

  return (
    <div className={cn(s.content, 'w-full pl-10')}>
      <Portal title={t('dsb.workspace.all_communities')} desc={t('dsb.portal.communities.desc')} />
      {children}
    </div>
  )
}

export default DashboardPostPage
