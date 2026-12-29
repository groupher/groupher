import { useState } from 'react'

import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'
import Input from '~/ui/Input'
import Select from '~/ui/Select'

import FilterTray from './FilterTray'
import RecordLookup from './RecordLookup'
import useSalon from './salon/filters'
import { type ObservationSearch, validateObservationSearch } from './search'

export default function McpRecordFilters({
  search,
  onSearch,
}: {
  search: ObservationSearch
  onSearch: (search: ObservationSearch) => void
}) {
  const s = useSalon()
  const { t } = useTrans()
  const [draft, setDraft] = useState(search)
  const resultLabels = {
    success: 'monitor.succeeded',
    rejected: 'monitor.rejected',
    failed: 'monitor.failed',
    unavailable: 'monitor.callUnavailable',
    unknown: 'monitor.unknown',
  } as const
  const results = [
    { value: '', label: t('logger.all') },
    ...Object.entries(resultLabels).map(([value, label]) => ({ value, label: t(label) })),
  ]
  const fields = [
    { key: 'tool', label: t('mcp_insights.tool') },
    { key: 'failureStage', label: t('mcp_insights.stage') },
    { key: 'login', label: t('monitor.login') },
  ] as const
  const apply = () =>
    onSearch({
      ...validateObservationSearch({
        ...search,
        tool: draft.tool,
        result: draft.result,
        login: draft.login,
        failureStage: draft.failureStage,
      }),
      cursor: undefined,
      recordId: undefined,
    })
  const chips = [...fields, { key: 'result' as const, label: t('mcp_insights.result') }].flatMap(
    (field) =>
      search[field.key]
        ? [
            {
              key: field.key,
              label: `${field.label} · ${search[field.key]}`,
              onRemove: () => onSearch({ ...search, [field.key]: undefined, cursor: undefined }),
            },
          ]
        : [],
  )
  return (
    <FilterTray chips={chips}>
      <RecordLookup
        label={'mcp_insights.call_id'}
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
      {fields.map((field) => (
        <label key={field.key} className={s.field}>
          {field.label}
          <Input
            value={draft[field.key] ?? ''}
            width={s.width}
            className={s.input}
            onChange={(event) =>
              setDraft({ ...draft, [field.key]: event.target.value.slice(0, 128) })
            }
            onEnter={apply}
          />
        </label>
      ))}
      <label className={s.field}>
        {t('mcp_insights.result')}
        <Select
          className={s.select}
          options={results}
          value={results.find((option) => option.value === (draft.result ?? ''))}
          onChange={(option) => {
            if (!Array.isArray(option))
              setDraft({ ...draft, result: String(option.value) || undefined })
          }}
        />
      </label>
      <Button ghost size='small' onClick={apply}>
        {t('mcp_insights.apply')}
      </Button>
    </FilterTray>
  )
}
