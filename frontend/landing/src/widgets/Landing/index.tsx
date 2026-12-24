'use client'

/* *
 * LandingPage
 */

import * as Icon from '@groupher/icons/site'
import { useInView } from 'motion/react'
import { lazy, Suspense, useRef } from 'react'

import { DASH_SITE_URL } from '~/config'
import { ROUTE } from '~/const/route'
import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'
import Tooltip from '~/ui/Tooltip'
import LeftRightFaqList from '~/unit/FaqList/LeftRightList'

import CoverMotionProvider from '../../stores/coverMotion/Provider'
import ArticlesIntroTabs from './ArticlesIntroTabs'
import CommunityHeroScene from './CommunityHeroScene'
import CoversPreview from './CoversPreview'
import Footer from './Footer'
import JoinOurCommunity from './JoinOurCommunity'
import useSalon, { cn } from './salon'

const BatteryBento = lazy(() => import('./BatteryBento'))
const DashboardIntros = lazy(() => import('./DashboardIntros'))
const McpDemo = lazy(() => import('./McpDemo'))
const CompareDev = lazy(() => import('./CompareDev'))
const UsersWall = lazy(() => import('./UsersWall'))

export default function Landing() {
  const s = useSalon()
  const { t } = useTrans()
  const mcpDemo = useRef<HTMLDivElement>(null)
  const loadMcpDemo = useInView(mcpDemo, { margin: '400px 0px', once: true })
  const faqKeys = [
    ['landing.faq.0.title', 'landing.faq.0.body'],
    ['landing.faq.1.title', 'landing.faq.1.body'],
    ['landing.faq.2.title', 'landing.faq.2.body'],
    ['landing.faq.3.title', 'landing.faq.3.body'],
    ['landing.faq.4.title', 'landing.faq.4.body'],
    ['landing.faq.5.title', 'landing.faq.5.body'],
  ] as const
  const faqs = faqKeys.map(([titleKey, bodyKey], index) => ({
    id: `${titleKey}:${bodyKey}`,
    title: t(titleKey),
    body: t(bodyKey),
    index,
  }))

  return (
    <div className={cn(s.wrapper, 'landing-scene')} data-testid='landing-page'>
      {/* <DashboardIntros /> */}
      {/* <PatternBg /> */}
      <div className='landing-opening-backdrop bg-pageBg' aria-hidden='true' />
      <div className={s.inner}>
        {/* <BgGlow wallpaper={wallpaper} /> */}
        <CoverMotionProvider>
          <div className={s.firstScreen}>
            <div className={s.hero}>
              <div className={s.banner}>
                {/* <div className={s.githubInfo}>
            <GithubSVG className={s.githubIcon} style={s.githubIconStyle} />
            <a
              href='https://github.com/groupher/groupher'
              target='_blank'
              rel='noreferrer'
              className={s.githubText}
              style={s.textGradientStyle}
            >
              Github
            </a>
          </div> */}
                <h1 className={s.title}>{t('landing.hero.title')}</h1>
                <div className={s.desc}>{t('landing.hero.desc')}</div>
                <div className={s.desc}>{t('landing.hero.subline')}</div>

                <div className={s.buttonGroup}>
                  <Button space={8} onClick={() => window.location.assign(ROUTE.APPLY)}>
                    {t('landing.hero.cta.start')}
                  </Button>

                  <Tooltip
                    accessibleContent
                    content={
                      <div className={s.demoPanel}>
                        <a href={`/${ROUTE.HOME}`} className={s.demoItem}>
                          <div className={s.demoItemTitle}>{t('landing.hero.demo.official')}</div>
                          <Icon.OpenExternal className={s.outLink} />
                        </a>
                        <a href={`${DASH_SITE_URL}/${ROUTE.HOME}`} className={s.demoItem}>
                          <div className={s.demoItemTitle}>{t('landing.hero.demo.dashboard')}</div>

                          <Icon.OpenExternal className={s.outLink} />
                        </a>
                      </div>
                    }
                    placement='bottom'
                    delay={200}
                    offset={[1, 5]}
                  >
                    <Button soft noBorder space={5}>
                      {t('landing.hero.cta.demo')} <Icon.CaretLeft className={s.arrow} />
                    </Button>
                  </Tooltip>
                </div>
              </div>
              <CommunityHeroScene />
            </div>

            <CoversPreview />
          </div>

          <ArticlesIntroTabs />
        </CoverMotionProvider>

        <Suspense fallback={null}>
          <BatteryBento />
        </Suspense>

        <Suspense fallback={null}>
          <DashboardIntros />
        </Suspense>

        <div ref={mcpDemo} className='min-h-96'>
          {loadMcpDemo && (
            <Suspense fallback={null}>
              <McpDemo />
            </Suspense>
          )}
        </div>

        <Suspense fallback={null}>
          <CompareDev />
        </Suspense>

        <Suspense fallback={null}>
          <UsersWall />
        </Suspense>

        <section className={s.faqWrapper}>
          <LeftRightFaqList sections={faqs} />
        </section>

        <JoinOurCommunity />

        <Footer />
      </div>
    </div>
  )
}
