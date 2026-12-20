'use client'

import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import { useDsbShellSession } from '~/stores/dsbShell/hooks'

import MenuState from './MenuState'

export default function SideMenu() {
  const { slug } = useCommunity()
  const { accountScope } = useAccount()
  const { demoMode } = useDsbShellSession()
  return <MenuState key={`${slug}:${accountScope}:${demoMode}`} />
}
