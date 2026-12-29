import * as Logo from '@groupher/icons/logos'

import { DOCS, FEEDBACK, ROUTE } from '~/const/route'
import useTrans from '~/hooks/useTrans'

import useSalon from '../salon/static_footer'

const GROUPS = [
  {
    title: 'landing.static_footer.product',
    links: [
      ['landing.oss.link', `/${ROUTE.OSS}`],
      ['landing.static_footer.pricing', `/${ROUTE.PRICE}`],
      ['landing.static_footer.book_demo', `/${ROUTE.BOOK_DEMO}`],
      ['landing.brand.title', '/brand'],
      ['landing.static_footer.create', ROUTE.APPLY],
    ],
  },
  {
    title: 'landing.static_footer.community',
    links: [
      ['landing.official_community', `/${ROUTE.HOME}`],
      ['landing.static_footer.docs', DOCS],
      ['landing.static_footer.feedback', FEEDBACK],
    ],
  },
] as const

export default function StaticFooter() {
  const s = useSalon()
  const { t } = useTrans()

  return (
    <footer className={s.wrapper}>
      <div className={s.inner}>
        <div className={s.main}>
          <div className={s.brand}>
            <a href='/' className={s.brandLink}>
              <Logo.Groupher aria-hidden='true' className={s.logo} />
              <span>Groupher</span>
            </a>
            <p className={s.tagline}>{t('landing.hero.title').replace(/<\/?em>/g, '')}</p>
            <a
              href='https://github.com/groupher/groupher'
              target='_blank'
              rel='noopener noreferrer'
              aria-label='Groupher on GitHub'
              className={s.socialLink}
            >
              <Logo.GitHub className={s.socialIcon} />
            </a>
          </div>

          {GROUPS.map((group) => (
            <div className={s.column} key={group.title}>
              <h3 className={s.columnTitle}>{t(group.title)}</h3>
              <div className={s.links}>
                {group.links.map(([title, href]) => (
                  <a className={s.link} href={href} key={title}>
                    {t(title)}
                  </a>
                ))}
              </div>
            </div>
          ))}
        </div>

        <div className={s.bottom}>
          <span>Made in ChengDu</span>
          <span>{t('landing.static_footer.report')}</span>
        </div>
      </div>
    </footer>
  )
}
