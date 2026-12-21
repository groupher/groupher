import * as Icon from '@groupher/icons/site'
import { createFileRoute } from '@tanstack/react-router'

import { DSB_ROUTE } from '~/const/route'
import useTrans from '~/hooks/useTrans'
import DsbCovers from '~/unit/DsbCovers'

export const Route = createFileRoute('/$community/cms')({
  component: CMSCoversPage,
})

function CMSCoversPage() {
  const { t } = useTrans()

  return (
    <DsbCovers
      config={{
        title: t('dsb.covers.cms.title'),
        desc: t('dsb.covers.cms.desc'),
        items: [
          {
            groupTitle: t('dsb.workspace.content'),
            items: [
              {
                title: t('dsb.menu.post'),
                desc: t('dsb.covers.item.posts.desc'),
                seg: DSB_ROUTE.POST,
                Icon: Icon.Link,
              },
              {
                title: t('dsb.appearance.kanban'),
                desc: t('dsb.menu.kanban.content'),
                seg: DSB_ROUTE.KANBAN,
                Icon: Icon.Kanban,
              },
              {
                title: t('dsb.menu.changelog'),
                desc: t('dsb.covers.item.changelog_manage.desc'),
                seg: DSB_ROUTE.CHANGELOG,
                Icon: Icon.Palette,
              },
              {
                title: t('dsb.menu.doc'),
                desc: t('dsb.covers.item.docs.desc'),
                seg: DSB_ROUTE.DOC,
                Icon: Icon.Article,
              },
            ],
          },
          {
            groupTitle: t('dsb.workspace.library'),
            items: [
              {
                title: t('dsb.menu.assets'),
                desc: t('dsb.covers.item.assets.desc'),
                seg: DSB_ROUTE.ASSETS,
                Icon: Icon.Stack,
              },
              {
                title: t('dsb.menu.tags'),
                desc: t('dsb.covers.item.tags.desc'),
                seg: DSB_ROUTE.TAGS,
                Icon: Icon.Kanban,
              },
            ],
          },
          {
            groupTitle: t('dsb.workspace.tools'),
            items: [
              {
                title: t('dsb.menu.broadcast'),
                desc: t('dsb.covers.item.broadcast.desc'),
                seg: DSB_ROUTE.BROADCAST,
                Icon: Icon.Link,
              },
              {
                title: t('dsb.workspace.import_export'),
                desc: t('dsb.workspace.import_export_unavailable'),
                seg: 'import-export',
                Icon: Icon.Article,
              },
            ],
          },
        ],
      }}
    />
  )
}
