import CurveLineSVG from '@groupher/icons/artwork/CurveLine'
import PostSVG from '@groupher/icons/site/Article'
import AuthSVG from '@groupher/icons/site/UserCircle'
import WebhookSVG from '@groupher/icons/site/Webhook'

import { COLOR } from '~/const/colors'
import useTrans from '~/hooks/useTrans'
import { mockUsers } from '~/mock'
import Checker from '~/ui/Checker'
import Facepile from '~/ui/Facepile/LandingPage'
import ArticleCatStatus from '~/unit/ArticleCatStatus'
import CommentsCount from '~/unit/CommentsCount'

import useSalon, { cn } from '../../salon/dashboard_intros/cms_tab/content_card'

export default function ContentCard() {
  const { t } = useTrans()
  const s = useSalon()

  const users = mockUsers(3)

  return (
    <div className={s.wrapper}>
      <div className={cn(s.tip, 'top-24 left-20')}>
        <AuthSVG className={s.tipLogo} />
        {t('landing.dashboard.post.demo.moderate')}
      </div>
      <div className={cn(s.tip, 'top-36 left-16')}>
        <WebhookSVG className={s.tipLogo} />
        {t('landing.dashboard.post.demo.webhook')}
      </div>
      <div className={cn(s.tip, 'top-48 left-12')}>
        <PostSVG className={s.tipLogo} />
        {t('landing.dashboard.post.demo.audit')}
      </div>

      <CurveLineSVG className={s.curveLine} />
      <div className={s.item}>
        <div className={s.falseChecker} />
        <div className={s.bar} />
      </div>

      <div className={cn(s.item, s.itemGrey)}>
        <div className={s.falseChecker} />
        <div className={s.bar} />
      </div>

      <div className={s.item}>
        <div className={s.falseChecker} />
        <div className={s.bar} />
      </div>

      <div className={cn(s.item, s.itemGrey)}>
        <div className={s.falseChecker} />
        <div className={s.bar} />
      </div>

      <div className={s.item}>
        <div className={s.falseChecker} />
        <div className={s.bar} />
      </div>

      <div className={s.item}>
        <div className={s.falseChecker} />
        <div className={s.bar} />
      </div>
      <div className={cn(s.item, s.itemBlue, 'opacity-70 pl-6')}>
        <Checker checked size='small' color={COLOR.BLUE} />
        <div className={s.title}>{t('landing.dashboard.post.demo.offline')}</div>
        <ArticleCatStatus left={2} right={3} />
        <CommentsCount count={8} size='medium' left={3} right={4} />

        <Facepile users={users} className='-mt-0.5 scale-90' />
      </div>
      <div className={s.item}>
        <div className={s.falseChecker} />
        <div className={s.bar} />
      </div>
      <div className={cn(s.item, s.itemGrey)}>
        <div className={s.falseChecker} />
        <div className={s.bar} />
      </div>
      <div className={s.item}>
        <div className={s.falseChecker} />
        <div className={s.bar} />
      </div>
    </div>
  )
}
