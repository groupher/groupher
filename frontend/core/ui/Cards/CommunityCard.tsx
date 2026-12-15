/*
 * cards for job MasonryCards view
 */

import UserSVG from '@groupher/icons/site/User'
import type { FC } from 'react'

import { cutRest } from '~/fmt'
import Img from '~/Img'
import { Link } from '~/platform'
import type { TCommunity } from '~/spec'
import DotDivider from '~/ui/DotDivider'

import useSalon from './salon/community_card'

type TProps = {
  item: TCommunity
}

const CommunityCard: FC<TProps> = ({ item: { logo, title, slug, desc } }) => {
  const s = useSalon()
  const communitySlug = slug ?? ''

  return (
    <div key={communitySlug} className={s.wrapper}>
      <div className={s.header}>
        <Img src={logo ?? ''} className={s.communityLogo} />
        <div className={s.info}>
          <div className={s.title}>{title}</div>
          <div className={s.subInfo}>
            <Link
              href={`/${communitySlug}`}
              navigation='router'
              prefetch={false}
              className={s.rawLink}
            >
              {communitySlug}
            </Link>
            <DotDivider className='mx-1.5' />
            <div className={s.subsInfo}>
              <UserSVG className={s.userIcon} />
              <div className={s.userCount}>74</div>
            </div>
          </div>
        </div>
      </div>
      <div className={s.desc}>{cutRest(desc ?? '', 50)}</div>
    </div>
  )
}

export default CommunityCard
