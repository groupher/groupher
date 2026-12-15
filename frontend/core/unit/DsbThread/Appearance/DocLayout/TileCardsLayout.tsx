import AirBallonSVG from '@groupher/icons/artwork/AirBalloon'
import BookSVG from '@groupher/icons/site/Book'
import BillingSVG from '@groupher/icons/site/Receipt'
import AdminSVG from '@groupher/icons/site/ShieldStar'
import CmsSVG from '@groupher/icons/site/Stack'

import { cn } from '~/css'

import useSalon from './salon/tile_cards_layout'

export default function TileCardsLayout() {
  const s = useSalon()
  const descMedium = 'w-2/5'

  return (
    <div className={s.block}>
      <div className={s.grid}>
        <div className={s.card}>
          <BookSVG className={s.icon} />
          <div className={s.title} />
          <div className={cn(s.descBase, descMedium)} />
          <div className={s.desc} />
          <div className={s.footer}>
            <div className={s.circle} />
            <div className={s.meta} />
          </div>
        </div>

        <div className={s.card}>
          <AdminSVG className={s.icon} />
          <div className={s.title} />
          <div className={cn(s.descBase, descMedium)} />
          <div className={s.desc} />
          <div className={s.footer}>
            <div className={s.circle} />
            <div className={s.meta} />
          </div>
        </div>

        <div className={s.card}>
          <BillingSVG className={s.icon} />
          <div className={s.title} />
          <div className={cn(s.descBase, 'w-1/3')} />
          <div className={s.desc} />
          <div className={s.footer}>
            <div className={s.circle} />
            <div className={s.meta} />
          </div>
        </div>

        <div className={s.card}>
          <AirBallonSVG className={s.icon} />
          <div className={s.title} />
          <div className={cn(s.descBase, descMedium)} />
          <div className={s.desc} />
          <div className={s.footer}>
            <div className={s.circle} />
            <div className={s.meta} />
          </div>
        </div>

        <div className={s.card}>
          <CmsSVG className={s.icon} />
          <div className={s.title} />
          <div className={cn(s.descBase, descMedium)} />
          <div className={s.desc} />
          <div className={s.footer}>
            <div className={s.circle} />
            <div className={s.meta} />
          </div>
        </div>
      </div>
    </div>
  )
}
