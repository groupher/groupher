import { GATE_ACTION } from '@groupher/contracts/gate'
import { useState } from 'react'

import useGate from '~/hooks/useGate'
import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'
import Input from '~/ui/Input'
import Select from '~/ui/Select'

import FilterTray from './FilterTray'
import RecordLookup from './RecordLookup'
import useSalon from './salon/filters'
import { type ObservationSearch, validateObservationSearch } from './search'

export default function LogRecordFilters({
  community,
  communityRef,
  search,
  onSearch,
}: {
  community?: string
  communityRef?: string
  search: ObservationSearch
  onSearch: (search: ObservationSearch) => void
}) {
  const s = useSalon()
  const { t } = useTrans()
  const gate = useGate(
    community ? { community: { slug: community, ref: communityRef ?? '' } } : undefined,
  )
  const canUser = community
    ? gate.can(GATE_ACTION.LOGGER_USER_READ, { scope: 'community', community })
    : gate.can(GATE_ACTION.LOGGER_PLATFORM_USER_READ)
  const [draft, setDraft] = useState(search)
  const levels = [
    { value: '', label: t('logger.all') },
    ...(['info', 'warning', 'error'] as const).map((value) => ({
      value,
      label: t(`logger.${value}`),
    })),
  ]
  const components = [
    { value: '', label: t('logger.all') },
    { value: 'command', label: t('logger.command') },
    { value: 'ticket_projection', label: t('logger.ticketProjection') },
  ]
  const apply = () =>
    onSearch({
      ...validateObservationSearch({
        ...search,
        level: draft.level,
        component: draft.component,
        login: draft.login,
      }),
      cursor: undefined,
      recordId: undefined,
    })
  const keys = ['level', 'component', 'login'] as const
  const chips = keys.flatMap((key) =>
    search[key]
      ? [
          {
            key,
            label: `${t(key === 'level' ? 'logger.level' : key === 'component' ? 'logger.component' : 'monitor.login')} · ${search[key]}`,
            onRemove: () => onSearch({ ...search, [key]: undefined, cursor: undefined }),
          },
        ]
      : [],
  )
  return (
    <FilterTray chips={chips}>
      <RecordLookup
        label={'monitor.eventId'}
        onOpen={(recordId) =>
          onSearch({
            ...search,
            recordId,
            recordTab: 'overview',
            recordParents: undefined,
            recordTrail: undefined,
          })
        }
      />
      <label className={s.field}>
        {t('logger.level')}
        <Select
          className={s.select}
          options={levels}
          value={levels.find((option) => option.value === (draft.level ?? ''))}
          onChange={(option) => {
            if (!Array.isArray(option))
              setDraft({
                ...draft,
                level:
                  option.value === 'info' || option.value === 'warning' || option.value === 'error'
                    ? option.value
                    : undefined,
              })
          }}
        />
      </label>
      <label className={s.field}>
        {t('logger.component')}
        <Select
          className={s.select}
          options={components}
          value={components.find((option) => option.value === (draft.component ?? ''))}
          onChange={(option) => {
            if (!Array.isArray(option))
              setDraft({
                ...draft,
                component:
                  option.value === 'command' || option.value === 'ticket_projection'
                    ? option.value
                    : undefined,
              })
          }}
        />
      </label>
      {canUser && (
        <label className={s.field}>
          {t('monitor.login')}
          <Input
            value={draft.login ?? ''}
            width={s.width}
            className={s.input}
            onChange={(event) => setDraft({ ...draft, login: event.target.value.slice(0, 128) })}
            onEnter={apply}
          />
        </label>
      )}
      <Button ghost size='small' onClick={apply}>
        {t('mcp_insights.apply')}
      </Button>
    </FilterTray>
  )
}
