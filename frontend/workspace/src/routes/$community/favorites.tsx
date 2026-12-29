import { createFileRoute } from '@tanstack/react-router'

import useTrans from '~/hooks/useTrans'
import Portal from '~/unit/DsbThread/Portal'
import useSalon from '~/unit/DsbThread/salon/placeholder'

export const Route = createFileRoute('/$community/favorites')({
  component: FavoritesPage,
})

function FavoritesPage() {
  const { t } = useTrans()
  const s = useSalon()
  return (
    <div className={s.wrapper}>
      <Portal title={t('dsb.workspace.favorites')} />
      <div className={s.holder}>{t('dsb.workspace.favorites_empty')}</div>
    </div>
  )
}
