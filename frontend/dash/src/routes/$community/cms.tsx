import PostSVG from '@groupher/icons/site/Article'
import KanbanSVG from '@groupher/icons/site/Kanban'
import BindSVG from '@groupher/icons/site/Link'
import ThemeSVG from '@groupher/icons/site/Palette'
import ContentSVG from '@groupher/icons/site/Stack'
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
            groupTitle: t('dsb.covers.group.content'),
            items: [
              {
                title: t('dsb.menu.assets'),
                desc: t('dsb.covers.item.assets.desc'),
                seg: DSB_ROUTE.ASSETS,
                Icon: ContentSVG,
              },
              {
                title: t('dsb.menu.post'),
                desc: t('dsb.covers.item.posts.desc'),
                seg: DSB_ROUTE.POST,
                Icon: BindSVG,
              },
              {
                title: t('dsb.menu.changelog'),
                desc: t('dsb.covers.item.changelog_manage.desc'),
                seg: DSB_ROUTE.CHANGELOG,
                Icon: ThemeSVG,
              },
              {
                title: t('dsb.menu.doc'),
                desc: t('dsb.covers.item.docs.desc'),
                seg: DSB_ROUTE.DOC,
                Icon: PostSVG,
              },
              {
                title: t('dsb.menu.tags'),
                desc: t('dsb.covers.item.tags.desc'),
                seg: DSB_ROUTE.TAGS,
                Icon: KanbanSVG,
              },
            ],
          },
          {
            groupTitle: t('dsb.covers.group.users'),
            items: [
              {
                title: t('dsb.menu.communities'),
                desc: t('dsb.covers.item.communities.desc'),
                seg: DSB_ROUTE.COMMUNITIES,
                Icon: BindSVG,
              },
              {
                title: t('dsb.menu.blackhouse'),
                desc: t('dsb.covers.item.blackhouse.desc'),
                seg: DSB_ROUTE.BLACKHOUSE,
                Icon: ThemeSVG,
              },
            ],
          },
          {
            groupTitle: t('dsb.covers.group.other'),
            items: [
              {
                title: t('dsb.menu.broadcast'),
                desc: t('dsb.covers.item.broadcast.desc'),
                seg: DSB_ROUTE.BROADCAST,
                Icon: BindSVG,
              },
              {
                title: t('dsb.menu.rss'),
                desc: t('dsb.covers.item.rss.desc'),
                seg: DSB_ROUTE.RSS,
                Icon: ThemeSVG,
              },
              {
                title: t('dsb.menu.inout'),
                desc: t('dsb.covers.item.inout.desc'),
                seg: DSB_ROUTE.INOUT,
                Icon: PostSVG,
              },
            ],
          },
        ],
      }}
    />
  )
}
