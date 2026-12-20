import * as Icon from '@groupher/icons/site'
import { createFileRoute } from '@tanstack/react-router'

import {
  DSB_ALIAS_ROUTE,
  DSB_APPEARANCE_ROUTE,
  DSB_CHANGELOG_ROUTE,
  DSB_KANBAN_ROUTE,
  DSB_DOC_ROUTE,
  DSB_DOC_LAYOUT_ROUTE,
  DSB_INFO_ROUTE,
  DSB_POST_ROUTE,
  DSB_ROUTE,
  DSB_SEO_ROUTE,
} from '~/const/route'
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
            groupTitle: t('dsb.covers.group.basic_info'),
            items: [
              {
                title: t('dsb.info.basic'),
                desc: t('dsb.covers.item.basic_info.desc'),
                seg: DSB_ROUTE.INFO,
                Icon: Icon.Link,
              },
              {
                title: t('dsb.info.logo'),
                desc: t('dsb.covers.item.logo.desc'),
                seg: `${DSB_ROUTE.INFO}/${DSB_INFO_ROUTE.LOGOS}`,
                Icon: Icon.Palette,
              },
              {
                title: t('dsb.info.social'),
                desc: t('dsb.covers.item.social.desc'),
                seg: `${DSB_ROUTE.INFO}/${DSB_INFO_ROUTE.SOCIAL}`,
                Icon: Icon.Article,
              },
              {
                title: t('common.other'),
                desc: t('dsb.covers.item.other.desc'),
                seg: `${DSB_ROUTE.INFO}/${DSB_INFO_ROUTE.OTHER}`,
                Icon: Icon.Kanban,
              },
            ],
          },
          {
            groupTitle: t('dsb.menu.seo'),
            items: [
              {
                title: t('dsb.seo.search_engine'),
                desc: t('dsb.covers.item.seo_search.desc'),
                seg: DSB_ROUTE.SEO,
                Icon: Icon.Link,
              },
              {
                title: t('dsb.seo.twitter'),
                desc: t('dsb.covers.item.twitter.desc'),
                seg: `${DSB_ROUTE.SEO}/${DSB_SEO_ROUTE.TWITTER}`,
                Icon: Icon.Palette,
              },
            ],
          },
          {
            groupTitle: t('dsb.menu.appearance'),
            items: [
              {
                title: t('dsb.appearance.layout'),
                desc: t('dsb.covers.item.layout.desc'),
                seg: DSB_ROUTE.APPEARANCE,
                Icon: Icon.Link,
              },
              {
                title: t('dsb.appearance.theme'),
                desc: t('dsb.appearance.theme.desc'),
                seg: `${DSB_ROUTE.APPEARANCE}/${DSB_APPEARANCE_ROUTE.THEME}`,
                Icon: Icon.Palette,
              },
              {
                title: t('dsb.appearance.wallpaper'),
                desc: t('dsb.appearance.wallpaper.desc'),
                seg: `${DSB_ROUTE.APPEARANCE}/${DSB_APPEARANCE_ROUTE.WALLPAPER}`,
                Icon: Icon.Palette,
              },
              {
                title: t('dsb.appearance.post'),
                desc: t('dsb.covers.item.post.desc'),
                seg: `${DSB_ROUTE.POST}/${DSB_POST_ROUTE.LAYOUT}`,
                Icon: Icon.Article,
              },
              {
                title: t('dsb.appearance.kanban'),
                desc: t('dsb.covers.item.kanban.desc'),
                seg: `${DSB_ROUTE.KANBAN}/${DSB_KANBAN_ROUTE.LAYOUT}`,
                Icon: Icon.Kanban,
              },
              {
                title: t('dsb.appearance.changelog'),
                desc: t('dsb.covers.item.changelog.desc'),
                seg: `${DSB_ROUTE.CHANGELOG}/${DSB_CHANGELOG_ROUTE.LAYOUT}`,
                Icon: Icon.Globe,
              },
              {
                title: t('dsb.menu.doc'),
                desc: t('dsb.appearance.doc.desc'),
                seg: `${DSB_ROUTE.DOC}/${DSB_DOC_ROUTE.LAYOUT}/${DSB_DOC_LAYOUT_ROUTE.COVER}`,
                Icon: Icon.Article,
              },
            ],
          },
          {
            groupTitle: t('dsb.covers.group.alias'),
            items: [
              {
                title: t('dsb.alias.thread'),
                desc: t('dsb.covers.item.alias_thread.desc'),
                seg: DSB_ROUTE.ALIAS,
                Icon: Icon.Link,
              },
              {
                title: t('dsb.alias.kanban'),
                desc: t('dsb.covers.item.alias_kanban.desc'),
                seg: `${DSB_ROUTE.ALIAS}/${DSB_ALIAS_ROUTE.KANBAN}`,
                Icon: Icon.Palette,
              },
              {
                title: t('common.other'),
                desc: t('dsb.covers.item.alias_other.desc'),
                seg: `${DSB_ROUTE.ALIAS}/${DSB_ALIAS_ROUTE.OTHERS}`,
                Icon: Icon.Article,
              },
            ],
          },
          {
            groupTitle: t('dsb.covers.group.other'),
            items: [
              {
                title: t('dsb.menu.threads'),
                desc: t('dsb.covers.item.overview.desc'),
                seg: DSB_ROUTE.THREADS,
                Icon: Icon.Link,
              },
              {
                title: t('dsb.menu.rss'),
                desc: t('dsb.covers.item.rss.desc'),
                seg: DSB_ROUTE.RSS,
                Icon: Icon.Palette,
              },
              {
                title: t('dsb.menu.header'),
                desc: t('dsb.covers.item.header.desc'),
                seg: `${DSB_ROUTE.CLASSIC}`,
                Icon: Icon.Article,
              },
              {
                title: t('dsb.menu.footer'),
                desc: t('dsb.covers.item.footer.desc'),
                seg: `${DSB_ROUTE.FOOTER}`,
                Icon: Icon.Kanban,
              },
              {
                title: t('dsb.menu.admins'),
                desc: t('dsb.covers.item.admins.desc'),
                seg: `${DSB_ROUTE.ADMINS}`,
                Icon: Icon.Kanban,
              },
              {
                title: t('dsb.settings.review_bot'),
                desc: t('review_bot.settings'),
                seg: 'review-bot',
                Icon: Icon.Robot,
              },
              {
                title: t('dsb.menu.integrations'),
                desc: t('dsb.covers.integrations.desc'),
                seg: 'integrations',
                Icon: Icon.Link,
              },
            ],
          },
        ],
      }}
    />
  )
}
