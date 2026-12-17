import AirBallonSVG from '@groupher/icons/artwork/AirBalloon'
import * as Icon from '@groupher/icons/site'

import { cn } from '~/css'

import useSalon from './salon/tile_cards_layout'

export default function TileCardsLayout() {
  const s = useSalon()
  const descMedium = 'w-2/5'

  return (
    <div className={s.block}>
      <div className={s.grid}>
        <div className={s.card}>
          <Icon.Book className={s.icon} />
          <div className={s.title} />
          <div className={cn(s.descBase, descMedium)} />
          <div className={s.desc} />
          <div className={s.footer}>
            <div className={s.circle} />
            <div className={s.meta} />
          </div>
        </div>

        <div className={s.card}>
          <Icon.ShieldStar className={s.icon} />
          <div className={s.title} />
          <div className={cn(s.descBase, descMedium)} />
          <div className={s.desc} />
          <div className={s.footer}>
            <div className={s.circle} />
            <div className={s.meta} />
          </div>
        </div>

        <div className={s.card}>
          <Icon.Receipt className={s.icon} />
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
          <Icon.Stack className={s.icon} />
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
