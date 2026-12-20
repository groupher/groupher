import { useState } from 'react'

import useTrans from '~/hooks/useTrans'
import type { TTransKey } from '~/spec'
import Button from '~/ui/Buttons/Button'
import Input from '~/ui/Input'

import useSalon from './salon/filters'
import { validateObservationSearch } from './search'

export default function RecordLookup({
  label,
  api = false,
  onOpen,
}: {
  label: TTransKey
  api?: boolean
  onOpen: (id: string) => void
}) {
  const s = useSalon()
  const { t } = useTrans()
  const [value, setValue] = useState('')
  const [invalid, setInvalid] = useState(false)
  const open = () => {
    const id = validateObservationSearch({ recordId: value }, api ? 'api' : undefined)?.recordId
    setInvalid(!id)
    if (id) onOpen(id)
  }
  return (
    <div className={s.lookup}>
      <label className={s.field}>
        {t(label)}
        <Input
          value={value}
          width={s.width}
          className={s.input}
          onChange={(event) => {
            setValue(event.target.value.slice(0, api ? 128 : 36))
            setInvalid(false)
          }}
          onEnter={open}
        />
      </label>
      <Button ghost size='small' onClick={open}>
        {t('monitor.openRecord')}
      </Button>
      {invalid && (
        <p className={s.note} role='alert'>
          {t('monitor.invalidRecordId')}
        </p>
      )}
    </div>
  )
}
