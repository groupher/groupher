import * as Icon from '@groupher/icons/site'
import { createFileRoute } from '@tanstack/react-router'

import { DSB_ROUTE } from '~/const/route'
import useTrans from '~/hooks/useTrans'
import DsbCovers from '~/unit/DsbCovers'

export const Route = createFileRoute('/$community/settings')({
  component: SettingsCoversPage,
})

function SettingsCoversPage() {
  const { t } = useTrans()

  return (
    <DsbCovers
      config={{
        title: t('dsb.covers.settings.title'),
        desc: t('dsb.covers.settings.desc'),
        items: [
          {
            groupTitle: t('dsb.workspace.general'),
            items: [
              {
                title: t('dsb.menu.basic_info'),
                desc: t('dsb.covers.item.basic_info.desc'),
                seg: DSB_ROUTE.INFO,
                Icon: Icon.Link,
              },
              {
                title: t('dsb.pagi.browsing'),
                desc: t('dsb.pagi.description'),
                seg: DSB_ROUTE.BROWSING,
                Icon: Icon.Article,
              },
              {
                title: t('dsb.menu.seo'),
                desc: t('dsb.covers.item.seo_search.desc'),
                seg: DSB_ROUTE.SEO,
                Icon: Icon.Globe,
              },
              {
                title: t('dsb.menu.threads'),
                desc: t('dsb.covers.item.overview.desc'),
                seg: DSB_ROUTE.THREADS,
                Icon: Icon.Stack,
              },
            ],
          },
          {
            groupTitle: t('dsb.workspace.customize'),
            items: [
              {
                title: t('dsb.menu.appearance'),
                desc: t('dsb.appearance.theme.desc'),
                seg: 'appearance/theme',
                Icon: Icon.Palette,
              },
              {
                title: t('dsb.appearance.layout'),
                desc: t('dsb.covers.item.layout.desc'),
                seg: DSB_ROUTE.APPEARANCE,
                Icon: Icon.Kanban,
              },
              {
                title: t('dsb.menu.header'),
                desc: t('dsb.covers.item.header.desc'),
                seg: DSB_ROUTE.CLASSIC,
                Icon: Icon.Article,
              },
              {
                title: t('dsb.menu.footer'),
                desc: t('dsb.covers.item.footer.desc'),
                seg: DSB_ROUTE.FOOTER,
                Icon: Icon.Kanban,
              },
              {
                title: t('dsb.menu.alias'),
                desc: t('dsb.covers.item.alias_thread.desc'),
                seg: DSB_ROUTE.ALIAS,
                Icon: Icon.Link,
              },
            ],
          },
          {
            groupTitle: t('dsb.settings.team'),
            items: [
              {
                title: t('dsb.menu.admins'),
                desc: t('dsb.covers.item.admins.desc'),
                seg: DSB_ROUTE.ADMINS,
                Icon: Icon.Users,
              },
            ],
          },
          {
            groupTitle: t('dsb.settings.moderation'),
            items: [
              {
                title: t('dsb.settings.review_bot'),
                desc: t('review_bot.settings'),
                seg: 'review-bot',
                Icon: Icon.Robot,
              },
            ],
          },
          {
            groupTitle: t('dsb.menu.integrations'),
            items: [
              {
                title: t('dsb.menu.domain'),
                desc: t('dsb.menu.domain'),
                seg: DSB_ROUTE.DOMAIN,
                Icon: Icon.Globe,
              },
              {
                title: t('dsb.menu.third_part'),
                desc: t('dsb.menu.third_part'),
                seg: DSB_ROUTE['THIRD-PART'],
                Icon: Icon.Link,
              },
              {
                title: t('dsb.menu.widgets'),
                desc: t('dsb.menu.widgets'),
                seg: DSB_ROUTE.WIDGETS,
                Icon: Icon.Stack,
              },
              {
                title: t('dsb.workspace.rss'),
                desc: t('dsb.covers.item.rss.desc'),
                seg: DSB_ROUTE.RSS,
                Icon: Icon.Link,
              },
            ],
          },
        ],
      }}
    />
  )
}
