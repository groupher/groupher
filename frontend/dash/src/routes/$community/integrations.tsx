import * as Icon from '@groupher/icons/site'
import { createFileRoute } from '@tanstack/react-router'

import { DSB_DOMAIN_ROUTE, DSB_ROUTE, DSB_THIRD_PART_ROUTE } from '~/const/route'
import useTrans from '~/hooks/useTrans'
import DsbCovers from '~/unit/DsbCovers'

export const Route = createFileRoute('/$community/integrations')({
  component: IntegrationsPage,
})

function IntegrationsPage() {
  const { t } = useTrans()

  return (
    <DsbCovers
      config={{
        title: t('dsb.covers.integrations.title'),
        desc: t('dsb.covers.integrations.desc'),
        items: [
          {
            groupTitle: t('dsb.covers.group.domain'),
            items: [
              {
                title: t('dsb.domain.platform'),
                desc: t('dsb.covers.item.platform_domain.desc'),
                seg: DSB_ROUTE.DOMAIN,
                Icon: Icon.Link,
              },
              {
                title: t('dsb.domain.custom'),
                desc: t('dsb.covers.item.custom_domain.desc'),
                seg: `${DSB_ROUTE.DOMAIN}/${DSB_DOMAIN_ROUTE.CUSTOM}`,
                Icon: Icon.Globe,
              },
            ],
          },
          {
            groupTitle: t('dsb.covers.group.third_part'),
            items: [
              {
                title: t('dsb.third_part.analytics'),
                desc: t('dsb.covers.item.analytics.desc'),
                seg: DSB_ROUTE['THIRD-PART'],
                Icon: Icon.Pulse,
              },
              {
                title: t('dsb.third_part.webhooks'),
                desc: t('dsb.covers.item.webhooks.desc'),
                seg: `${DSB_ROUTE['THIRD-PART']}/${DSB_THIRD_PART_ROUTE.WEBHOOKS}`,
                Icon: Icon.Webhook,
              },
              {
                title: t('dsb.third_part.bots'),
                desc: t('dsb.covers.item.bots.desc'),
                seg: `${DSB_ROUTE['THIRD-PART']}/${DSB_THIRD_PART_ROUTE.BOTS}`,
                Icon: Icon.Robot,
              },
              {
                title: t('dsb.third_part.email'),
                desc: t('dsb.covers.item.email.desc'),
                seg: `${DSB_ROUTE['THIRD-PART']}/${DSB_THIRD_PART_ROUTE.EMAIL}`,
                Icon: Icon.Envelope,
              },
              {
                title: t('dsb.third_part.content_sync'),
                desc: t('dsb.covers.item.content_sync.desc'),
                seg: `${DSB_ROUTE['THIRD-PART']}/${DSB_THIRD_PART_ROUTE.CONTENT_SYNC}`,
                Icon: Icon.Link,
              },
            ],
          },
        ],
      }}
    />
  )
}
