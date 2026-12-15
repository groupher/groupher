'use client'

/*
 *
 * ClassicSidebar
 * common sidebar include community badge, publisher, tags-bar ads .. etc,
 * used for classic layout
 *
 */

import LinkSVG from '@groupher/icons/site/Link'
import { lazy, Suspense } from 'react'

import useActiveTag from '~/hooks/useActiveTag'
import useCommunityDigestViewport from '~/hooks/useCommunityDigestViewport'
import useTrans from '~/hooks/useTrans'
import Img from '~/Img'
import { mockUsers } from '~/mock'
import { Link } from '~/platform'
import { callGEditor, callSyncSelector, listUsers } from '~/signal'
import useCommunity from '~/stores/community/hooks'
import PublishButton from '~/ui/Buttons/PublishButton'
import ImgFallback from '~/ui/ImgFallback'
import GetMe from '~/unit/GetMe'
import TagsBar from '~/unit/TagsBar'

import SocialBanner from '../SocialBanner'
import CommunityBrief from './CommunityBrief'
import useSalon from './salon'

const UniBar = lazy(() => import('../UniBar'))

export default function ThreadSidebar() {
  const { t } = useTrans()
  const { desc, homepage } = useCommunity()

  const { inView: showCommunityBadge } = useCommunityDigestViewport()
  const homepageUrl = homepage?.trim()
  const activeTag = useActiveTag()

  const s = useSalon()

  return (
    <div className={s.wrapper} data-test-id='thread-sidebar'>
      <div className={s.innerWrapper}>
        <div className={s.stickyWrapper}>
          <div className={s.showArea}>
            <SocialBanner />
            <div className={s.desc}>{desc}</div>
            <div className={s.homeLinks}>
              {homepageUrl && (
                <>
                  <LinkSVG className={s.linkIcon} />
                  <Link
                    data-testid='community-homepage'
                    href={homepageUrl}
                    navigation='document'
                    className={s.link}
                  >
                    {homepageUrl}
                  </Link>
                </>
              )}
              <div className='grow' />

              <GetMe />
            </div>
            <h3 className={s.title}>{t('team.member', 'titleCase')}</h3>
            <div className={s.joiners}>
              {mockUsers(5).map((user) => (
                <Img
                  key={user.login}
                  className={s.joinAvatar}
                  src={user.avatar ?? ''}
                  fallback={<ImgFallback user={user} />}
                />
              ))}
              <button type='button' className={s.moreNum} onClick={() => listUsers('drawer')}>
                +2
              </button>
            </div>
          </div>

          <div className={s.publish}>
            <PublishButton
              text='参与讨论'
              fullWidth
              onMenuSelect={(cat) => {
                callGEditor()
                setTimeout(() => callSyncSelector({ cat, tag: activeTag }), 500)
              }}
            />
          </div>

          <CommunityBrief />
          {!showCommunityBadge && <div className={s.divider} />}

          <div className={s.tagsBar}>
            <TagsBar />
          </div>
        </div>

        <Suspense fallback={null}>
          <div className={s.unibarWrapper}>
            <UniBar />
          </div>
        </Suspense>
      </div>
    </div>
  )
}
