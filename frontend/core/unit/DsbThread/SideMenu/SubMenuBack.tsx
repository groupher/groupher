import * as Icon from '@groupher/icons/site'
import { useNavigate } from '@tanstack/react-router'
import { type MouseEvent, useRef } from 'react'

import useTrans from '~/hooks/useTrans'
import { parseDsbPathname } from '~/platform'

import { runBeforeDashboardBack } from './beforeBack'
import { menuViewForPath, resolveReturnPath, workspaceFallbackHref } from './navigation'
import useSalon from './salon/sub_menu_back'
import useConfirmedWorkspaceLocation from './useConfirmedWorkspaceLocation'
import useWorkspaceMenuAccess from './useWorkspaceMenuAccess'

type TProps = {
  fallbackHref: string
  returnTo: string | null
  title?: Parameters<ReturnType<typeof useTrans>['t']>[0]
}

export default function SubMenuBack({
  fallbackHref,
  returnTo,
  title = 'dsb.menu.doc.back',
}: TProps) {
  const { t } = useTrans()
  const { pathname, searchStr } = useConfirmedWorkspaceLocation()
  const navigate = useNavigate()
  const meta = parseDsbPathname(pathname)
  const community = meta?.community ?? ''
  const s = useSalon()
  const navigating = useRef(false)
  const { canAccess, defaultPath } = useWorkspaceMenuAccess()
  const currentView = menuViewForPath(pathname)
  const defaultHref = defaultPath ? workspaceFallbackHref(community, defaultPath, searchStr) : null
  const backHref = resolveReturnPath(
    [returnTo, fallbackHref, defaultHref],
    community,
    currentView,
    canAccess,
  )

  const handleBack = async (event: MouseEvent<HTMLButtonElement>): Promise<void> => {
    event.preventDefault()
    if (navigating.current || !backHref) return

    navigating.current = true
    const canLeave = await runBeforeDashboardBack()
    if (!canLeave) {
      navigating.current = false
      return
    }

    try {
      await navigate({ to: backHref as never })
    } finally {
      navigating.current = false
    }
  }

  if (!backHref) return null

  return (
    <button type='button' className={s.wrapper} onClick={handleBack} aria-label={t(title)}>
      <Icon.CaretLeft className={s.backIcon} />
      <div className={s.title}>{t(title)}</div>
    </button>
  )
}
