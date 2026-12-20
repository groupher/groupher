import { type ReactNode, useId, useState } from 'react'

import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'

import useSalon from './salon/filters'

export default function FilterTray({
  chips,
  children,
}: {
  chips: { key: string; label: string; onRemove: () => void }[]
  children: ReactNode
}) {
  const s = useSalon()
  const { t } = useTrans()
  const [open, setOpen] = useState(false)
  const id = useId()
  return (
    <div className={s.wrapper}>
      <div className={s.chips}>
        <button
          type='button'
          className={s.toggle}
          aria-expanded={open}
          aria-controls={id}
          onClick={() => setOpen(!open)}
        >
          ＋ {t('monitor.filters')}
          {chips.length ? ` · ${chips.length}` : ''}
        </button>
        {chips.map((chip) => (
          <Button
            key={chip.key}
            ghost
            noBorder
            size='small'
            className={s.chip}
            ariaLabel={`${t('monitor.removeFilter')} ${chip.label}`}
            onClick={chip.onRemove}
          >
            <span className={s.chipText}>{chip.label} ×</span>
          </Button>
        ))}
      </div>
      {open && (
        <div id={id} className={s.controls}>
          {children}
        </div>
      )}
    </div>
  )
}
