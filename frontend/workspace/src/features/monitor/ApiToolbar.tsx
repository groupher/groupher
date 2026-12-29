import { useState } from 'react'

import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'
import Input from '~/ui/Input'
import Tabs from '~/ui/Switcher/Tabs'

import useSalon from './salon/api'
import type { TRecordType } from './spec'

export default function ApiToolbar({
  day,
  recordType,
  requestId,
  onApply,
}: {
  day: string
  recordType: TRecordType
  requestId?: string
  onApply: (day: string, type: TRecordType, requestId?: string) => void
}) {
  const s = useSalon()
  const { t } = useTrans()
  const [date, setDate] = useState(day)
  const [identity, setIdentity] = useState(requestId ?? '')
  const apply = () => onApply(date, recordType, identity.trim() || undefined)
  return (
    <div className={s.toolbar}>
      <div className={s.tabs}>
        <Tabs
          size='small'
          activeKey={recordType}
          bottomSpace={1.5}
          items={[
            { slug: 'REQUESTS', label: t('monitor.apiRequests') },
            { slug: 'DECISIONS', label: t('monitor.apiDecisions') },
          ]}
          onChange={(value) =>
            onApply(day, value === 'DECISIONS' ? 'DECISIONS' : 'REQUESTS', requestId)
          }
        />
      </div>
      <div className={s.actions}>
        <label>
          {t('monitor.day')}
          <Input
            id='monitor-api-day'
            type='date'
            value={date}
            width={s.date}
            className={s.input}
            onChange={(event) => setDate(event.target.value)}
            onEnter={apply}
          />
        </label>
        <label>
          {t('monitor.requestId')}
          <Input
            id='monitor-api-request'
            value={identity}
            width={s.search}
            className={s.input}
            onChange={(event) => setIdentity(event.target.value.slice(0, 128))}
            onEnter={apply}
          />
        </label>
        <Button ghost size='small' onClick={apply}>
          {t('mcp_insights.apply')}
        </Button>
      </div>
    </div>
  )
}
