/*
 *
 * AccountUnit
 *
 */

import * as Icon from '@groupher/icons/site'
import { useQuery } from '@tanstack/react-query'
import { useRouter } from '@tanstack/react-router'
import { type FC, useEffect, useState } from 'react'

import { ROUTE } from '~/const/route'
import useTrans from '~/hooks/useTrans'
import Img from '~/Img'
import { signOut } from '~/oauth'
import { Link } from '~/platform'
import { inboxSummary } from '~/query/inbox'
import type { TSpace, TUser } from '~/spec'
import useAccount from '~/stores/account/hooks'
import ImgFallback from '~/ui/ImgFallback'
import ThemeSwitch from '~/ui/ThemeSwitch'
import Tooltip from '~/ui/Tooltip'
import AccountConnections from '~/unit/AccountConnections'
import AccountSessionDrawer from '~/unit/AccountSessionDrawer'
import MyReports from '~/unit/AlertWall/MyReports'

import Inbox from './Inbox'
import useSalon, { cn } from './salon/logged_in_account'

type TProps = {
  withName?: boolean
  user: TUser
  workspace?: boolean
  beforeLogout?: () => Promise<boolean>
} & TSpace

const LoggedInAccount: FC<TProps> = ({ user, workspace = false, beforeLogout }) => {
  const s = useSalon()
  const { t } = useTrans()
  const router = useRouter()
  const [showSessions, setShowSessions] = useState(false)
  const [showConnections, setShowConnections] = useState(false)

  useEffect(() => {
    if (new URL(window.location.href).searchParams.has('oauthLink')) setShowConnections(true)
  }, [])
  const { accountScope } = useAccount()
  const candidateScope =
    import.meta.env.DEV && import.meta.env.MODE === 'test' ? accountScope : null
  const [inboxScope, setInboxScope] = useState<string | null>(null)
  useEffect(() => setInboxScope(null), [candidateScope])
  const mailbox = useQuery({ ...inboxSummary(candidateScope ?? ''), enabled: !!candidateScope })
  const [showReports, setShowReports] = useState(false)

  const { avatar, nickname, login } = user

  return (
    <>
      <AccountConnections show={showConnections} onClose={() => setShowConnections(false)} />
      <AccountSessionDrawer show={showSessions} onClose={() => setShowSessions(false)} />
      {candidateScope && inboxScope === candidateScope && (
        <Inbox key={candidateScope} scope={candidateScope} onClose={() => setInboxScope(null)} />
      )}
      <MyReports show={showReports} onClose={() => setShowReports(false)} />
      <Tooltip
        accessibleContent
        offset={[18, 5]}
        content={
          <div className={s.panel}>
            <div className={s.baseInfo}>
              <div className={s.userName}>{nickname}</div>
            </div>
            {workspace ? (
              <>
                <div className={s.menuBar}>
                  <span>{t('account.menu.profile')}</span>
                  <span className={s.loginBy}>@{login}</span>
                </div>
                <div className={s.menuBar}>
                  <span>{t('dsb.workspace.personal_theme')}</span>
                  <ThemeSwitch />
                </div>
              </>
            ) : (
              <>
                <div className={s.menuBar}>
                  <div className={s.menuTitle}>{t('account.menu.settings')}</div>
                  <Icon.Settings className={s.icon} />
                </div>
                <div className={s.menuBar}>
                  <div className={s.menuTitle}>{t('account.menu.profile')}</div>
                </div>
              </>
            )}
            {candidateScope && (
              <button
                type='button'
                className={s.menuBar}
                onClick={() => setInboxScope(candidateScope)}
              >
                {t('inbox.title')}
                {mailbox.isSuccess && !mailbox.isFetching && !!mailbox.data.unreadTotalCount && (
                  <span aria-live='polite'>{mailbox.data.unreadTotalCount}</span>
                )}
              </button>
            )}
            <button type='button' className={s.menuBar} onClick={() => setShowConnections(true)}>
              <span className={s.menuTitle}>{t('account.connections.title')}</span>
            </button>
            <button
              type='button'
              aria-label='Login & devices'
              className={s.menuBar}
              onClick={() => setShowSessions(true)}
            >
              <span className={s.menuTitle}>Login &amp; devices</span>
              <Icon.Desktop className={s.icon} />
            </button>
            <button
              type='button'
              aria-label={t('alert_wall.my_reports')}
              className={s.menuBar}
              onClick={() => setShowReports(true)}
            >
              <span className={s.menuTitle}>{t('alert_wall.my_reports')}</span>
            </button>
            <div className={s.divider} />
            <div className={s.menuBar}>
              <div className={s.menuTitle}>{t('account.menu.guide')}</div>
            </div>
            <div className={s.menuBar}>
              <div className={s.menuTitle}>{t('account.menu.shortcuts')}</div>
              <Icon.Command className={s.icon} />
            </div>
            {/* <MenuBar>主题?</MenuBar> */}
            <Link href={ROUTE.APPLY} navigation='document' className={s.linkable}>
              <div className={s.menuBar}>
                <div className={s.menuTitle}>{t('account.menu.create_community')}</div>
                <Icon.Create className={s.icon} />
              </div>
            </Link>
            <div className={s.divider} />
            <button
              type='button'
              aria-label='Log out'
              className={cn(s.menuBar, s.warningActive)}
              onClick={async () => {
                if (beforeLogout && !(await beforeLogout())) return
                await signOut(() => void router.invalidate())
              }}
            >
              <span className={s.menuTitle}>{t('account.menu.logout')}</span>
              <Icon.SignOut className={s.logoutIcon} />
            </button>
          </div>
        }
        placement={workspace ? 'top-start' : 'bottom-end'}
        trigger='click'
        noPadding
      >
        <Img
          src={avatar ?? ''}
          alt='Open account menu'
          fallback={<ImgFallback user={user} />}
          className={s.avatar}
          clickable
        />
      </Tooltip>
    </>
  )
}

export default LoggedInAccount
