import { useParams } from '@tanstack/react-router'

import TYPE from '~/const/type'
import Drawer from '~/ui/@Drawer'

import AccountPostFallback from './AccountPostFallback'

export default function AccountPostDrawer() {
  const { id } = useParams({ strict: false })
  return (
    <Drawer type={TYPE.DRAWER.POST_VIEW} resetKey={`POST:${id}`}>
      <AccountPostFallback />
    </Drawer>
  )
}
