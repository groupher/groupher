import LinkSVG from '@groupher/icons/site/Link'

import { COMMUNITY_LAYOUT, BRAND_LAYOUT } from '~/const/layout'
import { THREAD } from '~/const/thread'
import { prettyURL } from '~/fmt'
import { assetSrc } from '~/helper'
import useLayout from '~/hooks/useLayout'
import useViewingThread from '~/hooks/useViewingThread'
import Img from '~/Img'
import { Link } from '~/platform'
import useCommunity from '~/stores/community/hooks'
import ArrowButton from '~/ui/Buttons/ArrowButton'
import ImgFallback from '~/ui/ImgFallback'

import useSalon from '../salon/sidebar_layout/community_brief'

export default function CommunityBrief() {
  const s = useSalon()

  const navigate = useNavigate()
  const { logo, slug, title, desc, homepage } = useCommunity()
  const activeThread = useViewingThread()
  const { communityLayout, brandLayout } = useLayout()

  return (
    <div className={s.wrapper}>
      {brandLayout !== BRAND_LAYOUT.TEXT && (
        <div className={s.logoBox}>
          <Img
            src={assetSrc(logo ?? '')}
            className={s.logo}
            fallback={<ImgFallback title={title} />}
          />
        </div>
      )}

      {brandLayout !== BRAND_LAYOUT.LOGO && <h2 className={s.title}>{title}</h2>}
      <div className={s.desc}>{desc}</div>

      {communityLayout === COMMUNITY_LAYOUT.SIDEBAR && activeThread === THREAD.DOC && (
        <ArrowButton
          top={12}
          left={-2}
          leftLayout
          onClick={() => void navigate({ to: `/${slug}` as never })}
        >
          返回社区
        </ArrowButton>
      )}

      {homepage && (
        <div className={s.homeLink}>
          <div className={s.linkIconBox}>
            <LinkSVG className={s.linkIcon} />
          </div>
          <Link href={homepage} navigation='document' className={s.link}>
            {prettyURL(homepage)}
          </Link>
        </div>
      )}
    </div>
  )
}
import { useNavigate } from '@tanstack/react-router'
