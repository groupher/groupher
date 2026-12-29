import { assetSrc } from '~/helper'
import Img from '~/Img'
import ImgFallback from '~/ui/ImgFallback'

import useSalon from './salon/mcp'
import type { Grant } from './spec'

export default function GrantCommunity({ community }: Pick<Grant, 'community'>) {
  const s = useSalon()
  const name = community.title || community.slug
  const fallback = <ImgFallback title={name} size='small' />
  return (
    <span className={s.community} title={community.slug}>
      <span className={s.logo}>
        {community.logo ? (
          <Img
            src={assetSrc(community.logo)}
            className={s.logo}
            alt=''
            noLazy
            fallback={fallback}
          />
        ) : (
          fallback
        )}
      </span>
      <span className='truncate'>{name}</span>
    </span>
  )
}
