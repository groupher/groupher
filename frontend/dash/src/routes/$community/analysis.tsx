import TrendSVG from '@groupher/icons/site/TrendUp'
import { createFileRoute } from '@tanstack/react-router'

import { DSB_ROUTE } from '~/const/route'
import useTrans from '~/hooks/useTrans'
import DsbCovers from '~/unit/DsbCovers'

export const Route = createFileRoute('/$community/analysis')({
  component: AnalysisCoversPage,
})

function AnalysisCoversPage() {
  const { t } = useTrans()

  return (
    <DsbCovers
      config={{
        title: t('dsb.menu.analysis'),
        desc: t('dsb.covers.analysis.desc'),
        items: [
          {
            groupTitle: t('dsb.menu.analysis'),
            items: [
              {
                title: t('dsb.menu.trend'),
                desc: t('dsb.covers.item.trend.desc'),
                seg: DSB_ROUTE.TREND,
                Icon: TrendSVG,
              },
            ],
          },
        ],
      }}
    />
  )
}
