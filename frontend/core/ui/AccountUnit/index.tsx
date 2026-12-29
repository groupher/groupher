/*
 *
 * AccountUnit
 *
 */

import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import { requestLogin } from '~/auth'
import { COMMUNITY_LAYOUT } from '~/const/layout'
import useLayout from '~/hooks/useLayout'
import type { TSpace } from '~/spec'
import useAccount from '~/stores/account/hooks'

import LoggedInAccount from './LoggedInAccount'
import useSalon from './salon'

type TProps = {
  withName?: boolean
  workspace?: boolean
  beforeLogout?: () => Promise<boolean>
} & TSpace

const AccountUnit: FC<TProps> = ({
  withName = false,
  workspace = false,
  beforeLogout,
  ...spacing
}) => {
  const s = useSalon({ ...spacing, workspace, withName })

  const { isLogin, user, loading } = useAccount()
  const { communityLayout } = useLayout()

  if (loading) {
    return (
      <div className={s.wrapper}>
        <div className={s.loadingBox} />
      </div>
    )
  }

  return (
    <div className={s.wrapper}>
      {isLogin && user ? (
        <div className={s.hoverBox}>
          <LoggedInAccount user={user} beforeLogout={beforeLogout} workspace={workspace} />
        </div>
      ) : (
        <button
          type='button'
          aria-label='Sign in'
          className={s.hoverBox}
          onClick={() => requestLogin()}
        >
          <Icon.UserCircle className={s.unLoginIcon} />
        </button>
      )}
      {!isLogin && withName && <div className={s.nickname}>未登入</div>}
      {isLogin && withName && <div className={s.nickname}>{user?.nickname}</div>}
      {!workspace && communityLayout === COMMUNITY_LAYOUT.SIDEBAR && <div className='grow' />}
    </div>
  )
}

export default AccountUnit
