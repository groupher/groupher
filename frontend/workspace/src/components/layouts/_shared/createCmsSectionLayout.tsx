'use client'

import type { ReactNode } from 'react'

import { DSB_COVERS } from '~/const/route'
import { cn } from '~/css'
import useDsbCrumbItems from '~/hooks/useDsbCrumbItems'
import useTrans from '~/hooks/useTrans'
import { mockUsers } from '~/mock'
import type { TCrumbConfig, TTransKey } from '~/spec'
import { useDsbShellUi } from '~/stores/dsbShellUi'
import AdminList from '~/unit/DsbThread/AdminList'
import Portal from '~/unit/DsbThread/Portal'

import SettingsLayoutTabs from './SettingsLayoutTabs'

type TCmsSectionLayoutConfig = {
  breadcrumbAddon?: ReactNode
  crumbTitle: TTransKey
  desc?: TTransKey
  path: string
  seg: string
  showAdmins?: boolean
  hideTitle?: boolean
  title: TTransKey
  withBodyGap?: boolean
  withDivider?: boolean
}

const SECTION_BODY_GAP = 'mt-5'

/** Creates cms section layout from typed frontend shared inputs. */
export default function createCmsSectionLayout({
  breadcrumbAddon,
  crumbTitle,
  desc,
  path,
  seg,
  showAdmins = false,
  hideTitle = false,
  title,
  withBodyGap = true,
  withDivider = false,
}: TCmsSectionLayoutConfig) {
  const crumbConfig = {
    title: path === 'layout' ? 'dsb.settings.title' : 'dsb.crumb.cms',
    seg,
    toSeg: path === 'layout' ? DSB_COVERS.SETTINGS : DSB_COVERS.CMS,
    children: [{ title: crumbTitle, seg: `${seg}/${path}` }],
  } satisfies TCrumbConfig

  return function DsbCmsSectionLayout({ children }: { children: ReactNode }) {
    const { t } = useTrans()
    const crumbItems = useDsbCrumbItems(crumbConfig)
    const { submenuCollapsed } = useDsbShellUi()
    const adminList = showAdmins ? mockUsers(4) : null
    const hasBreadcrumbs = !submenuCollapsed && crumbItems.length > 0
    const visibleBreadcrumbAddon = hasBreadcrumbs ? breadcrumbAddon : undefined
    const hasPortalContent =
      hasBreadcrumbs || !!visibleBreadcrumbAddon || !hideTitle || !!desc || withDivider
    const sectionBodyClass = cn(
      'w-full',
      withBodyGap && hasPortalContent && !withDivider && SECTION_BODY_GAP,
    )

    return (
      <>
        {hasPortalContent && (
          <Portal
            title={t(title)}
            desc={desc ? t(desc) : undefined}
            hideTitle={hideTitle}
            crumbItems={crumbItems}
            breadcrumbAddon={visibleBreadcrumbAddon}
            addon={adminList ? <AdminList userList={adminList} /> : undefined}
            withDivider={path === 'layout' ? false : withDivider}
          />
        )}
        {path === 'layout' && <SettingsLayoutTabs />}
        <div className={sectionBodyClass}>{children}</div>
      </>
    )
  }
}
