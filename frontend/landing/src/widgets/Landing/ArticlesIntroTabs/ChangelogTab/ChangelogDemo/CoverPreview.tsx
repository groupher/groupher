import Cards2SVG from '@groupher/icons/landing/Cards2'
import * as Icon from '@groupher/icons/site'

import useSalon, {
  cn,
} from '../../../salon/articles_intro_tabs/changelog_tab/changelog_demo/cover_preview'

export default function CoverPreview() {
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={cn(s.dot, ' left-2')} />
      <div className={cn(s.dot, ' left-5')} />
      <div className={cn(s.dot, ' left-8')} />

      <div className={s.cardsWrapper}>
        <Icon.Cards className={s.cardsIcon} />
        <Cards2SVG className={s.cardsIcon} />
      </div>
    </div>
  )
}
