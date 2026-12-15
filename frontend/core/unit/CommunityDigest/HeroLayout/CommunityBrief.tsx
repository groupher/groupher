import MoreSVG from '@groupher/icons/site/More'

import { ANCHOR } from '~/const/dom'
import { BRAND_LAYOUT } from '~/const/layout'
import { assetSrc } from '~/helper'
import useActiveTag from '~/hooks/useActiveTag'
import useLayout from '~/hooks/useLayout'
import Img from '~/Img'
import { callGEditor, callSyncSelector } from '~/signal'
import useCommunity from '~/stores/community/hooks'
import AccountUnit from '~/ui/AccountUnit'
import Button from '~/ui/Buttons/Button'
import PublishButton from '~/ui/Buttons/PublishButton'
import ImgFallback from '~/ui/ImgFallback'

import useSalon from '../salon/hero_layout/community_brief'

export default function CommunityBrief() {
  const s = useSalon()
  const activeTag = useActiveTag()

  const { logo, title } = useCommunity()
  const { brandLayout } = useLayout()

  const COVER_IMAGE = '/banner-cover.webp'

  return (
    <div className={s.wrapper} id={ANCHOR.GLOBAL_HERO_ID}>
      <div className={s.accountWrapper}>
        <AccountUnit />
      </div>
      {COVER_IMAGE ? (
        <Img className={s.cover} src={COVER_IMAGE} noLazy />
      ) : (
        <div className={s.coverHolder} />
      )}
      <div className={s.main}>
        {brandLayout !== BRAND_LAYOUT.TEXT && (
          <div className={s.logoBox}>
            <Img
              className={s.logo}
              src={assetSrc(logo ?? '')}
              fallback={<ImgFallback title={title} />}
            />
          </div>
        )}

        <div className={s.communityInfo}>
          <h2 className={s.title}>{title}</h2>
        </div>

        <div className={s.actions}>
          <PublishButton
            text='参与讨论'
            onMenuSelect={(cat) => {
              callGEditor()
              setTimeout(() => callSyncSelector({ cat, tag: activeTag }), 500)
            }}
            offset={[0, 5]}
          />
          <Button ghost left={1} className='mt-0.5 scale-90'>
            <MoreSVG className={s.more} />
          </Button>
        </div>
      </div>
    </div>
  )
}
