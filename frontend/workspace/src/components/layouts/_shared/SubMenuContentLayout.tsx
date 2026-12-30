'use client'

import { useLocation } from '@tanstack/react-router'
import type { ReactNode } from 'react'

import { useDsbShellUi } from '~/stores/dsbShellUi'
import { MENU_VIEW } from '~/unit/DsbThread/constant'
import useSalon, { cn } from '~/unit/DsbThread/salon'
import { menuViewForPath } from '~/unit/DsbThread/SideMenu/navigation'

type TProps = {
  children: ReactNode
}

const CONTENT_INLINE_INSET = 'pl-10'
const COLLAPSED_CONTENT_INLINE_INSET = 'pl-0'

export default function SubMenuContentLayout({ children }: TProps) {
  const s = useSalon()
  const { submenuCollapsed } = useDsbShellUi()
  const { pathname } = useLocation()
  const importing = pathname.replace(/\/$/, '').endsWith('/doc/import')
  const isSettings = menuViewForPath(pathname) === MENU_VIEW.SETTINGS

  return (
    <div
      className={cn(
        s.content,
        'w-full min-w-0 transition-all duration-150 ease-out',
        submenuCollapsed && !isSettings
          ? COLLAPSED_CONTENT_INLINE_INSET
          : importing
            ? 'md:pl-10'
            : CONTENT_INLINE_INSET,
      )}
    >
      {children}
    </div>
  )
}
