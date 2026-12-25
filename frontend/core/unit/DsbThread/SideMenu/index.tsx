'use client'

import type { ReactNode } from 'react'

import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import { useDsbShellSession } from '~/stores/dsbShell/hooks'

import MenuState from './MenuState'

export default function SideMenu({ platformEntry }: { platformEntry?: ReactNode }) {
  const { slug } = useCommunity()
  const { accountScope } = useAccount()
  const { demoMode } = useDsbShellSession()
  return <MenuState key={`${slug}:${accountScope}:${demoMode}`} platformEntry={platformEntry} />
}
