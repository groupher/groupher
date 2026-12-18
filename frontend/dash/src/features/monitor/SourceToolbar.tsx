import { useState } from 'react'

import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'
import Input from '~/ui/Input'
import Tabs from '~/ui/Switcher/Tabs'
import { validDay } from '~/unit/MonitorGroups/periods'

import useSalon from './salon/api'

export default function SourceToolbar({
  view,
  requestId,
  onView,
  onApply,
  day,
  hideRequestFilter = false,
}: {
  view: string
  hideRequestFilter?: boolean
  requestId?: string
  onView: (view: 'findings' | 'records') => void
  day?: string
  onApply?: (requestId?: string, day?: string) => void
}) {
  const s = useSalon()
  const { t } = useTrans()
  const [value, setValue] = useState(requestId ?? '')
  const [date, setDate] = useState(day ?? '')
  const apply = () => onApply?.(value.trim() || undefined, validDay(date))
  return (
    <div className={s.toolbar} data-monitor-source-controls>
      <div className={s.tabs}>
        <Tabs
          size='small'
          activeKey={view}
          bottomSpace={1.5}
          items={[
            { slug: 'findings', label: t('monitor.findings') },
            { slug: 'records', label: t('monitor.records') },
          ]}
          onChange={(key) => onView(key === 'records' ? 'records' : 'findings')}
        />
      </div>
      {view === 'records' && !hideRequestFilter && (
        <div className={s.actions}>
          <label>
            {t('monitor.day')}
            <Input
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
              className={s.input}
              width={s.search}
              value={value}
              onChange={(event) => setValue(event.target.value.slice(0, 128))}
              onEnter={apply}
            />
          </label>
          <Button size='small' ghost onClick={apply}>
            {t('mcp_insights.apply')}
          </Button>
        </div>
      )}
    </div>
  )
}
