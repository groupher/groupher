import { useState } from 'react'

import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'
import Input from '~/ui/Input'
import Select from '~/ui/Select'

import { apiExecutionLabels as executionLabels, apiStageLabels as stageLabels } from './api-labels'
import FilterTray from './FilterTray'
import RecordLookup from './RecordLookup'
import useSalon from './salon/filters'
import { type ObservationSearch, validateObservationSearch } from './search'

type TKey =
  | 'status'
  | 'minDurationMs'
  | 'operationType'
  | 'login'
  | 'action'
  | 'reason'
  | 'executionStatus'
  | 'stage'
  | 'result'

export default function ApiRecordFilters({
  search,
  onSearch,
}: {
  search: ObservationSearch
  onSearch: (search: ObservationSearch) => void
}) {
  const s = useSalon()
  const { t } = useTrans()
  const keys: readonly TKey[] = [
    'status',
    'minDurationMs',
    'operationType',
    'login',
    'action',
    'reason',
    'executionStatus',
    'stage',
    'result',
  ]
  const [draft, setDraft] = useState<Record<TKey, string>>(
    () =>
      Object.fromEntries(keys.map((key) => [key, String(search[key] ?? '')])) as Record<
        TKey,
        string
      >,
  )
  const requests = search.recordType !== 'DECISIONS'
  const fields = requests
    ? [
        { key: 'status' as const, label: 'HTTP' },
        { key: 'minDurationMs' as const, label: t('monitor.minimumDuration') },
        { key: 'operationType' as const, label: t('monitor.operationType') },
        { key: 'login' as const, label: t('monitor.login') },
      ]
    : [
        { key: 'action' as const, label: t('monitor.action') },
        { key: 'reason' as const, label: t('monitor.reason') },
        { key: 'login' as const, label: t('monitor.login') },
      ]
  const executions = [
    { value: '', label: t('logger.all') },
    ...Object.entries(executionLabels).map(([value, label]) => ({ value, label: t(label) })),
  ]
  const stages = [
    { value: '', label: t('logger.all') },
    ...Object.entries(stageLabels).map(([value, label]) => ({ value, label: t(label) })),
  ]
  const results = [
    { value: '', label: t('logger.all') },
    { value: 'allow', label: t('monitor.allowed') },
    { value: 'deny', label: t('monitor.denied') },
  ]
  const apply = () =>
    onSearch({
      ...validateObservationSearch({ ...search, ...draft }, 'api'),
      view: 'records',
      cursor: undefined,
      recordId: undefined,
    })
  const labels = {
    status: 'HTTP',
    minDurationMs: t('monitor.minimumDuration'),
    operationType: t('monitor.operationType'),
    login: t('monitor.login'),
    action: t('monitor.action'),
    reason: t('monitor.reason'),
    executionStatus: t('monitor.execution'),
    stage: t('monitor.stage'),
    result: t('mcp_insights.result'),
  }
  const chips = keys.flatMap((key) =>
    search[key] != null
      ? [
          {
            key,
            label: `${labels[key]} · ${search[key]}`,
            onRemove: () => onSearch({ ...search, [key]: undefined, cursor: undefined }),
          },
        ]
      : [],
  )
  return (
    <FilterTray chips={chips}>
      <RecordLookup
        api
        label={search.recordType === 'DECISIONS' ? 'monitor.decisionId' : 'monitor.requestId'}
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
            value={draft[field.key]}
            type={field.key === 'status' || field.key === 'minDurationMs' ? 'number' : 'text'}
            width={s.width}
            className={s.input}
            onChange={(event) =>
              setDraft({ ...draft, [field.key]: event.target.value.slice(0, 128) })
            }
            onEnter={apply}
          />
        </label>
      ))}
      {requests ? (
        <label className={s.field}>
          {t('monitor.execution')}
          <Select
            className={s.select}
            options={executions}
            value={executions.find((option) => option.value === draft.executionStatus)}
            onChange={(option) => {
              if (!Array.isArray(option))
                setDraft({ ...draft, executionStatus: String(option.value) })
            }}
          />
        </label>
      ) : (
        <>
          <label className={s.field}>
            {t('monitor.stage')}
            <Select
              className={s.select}
              options={stages}
              value={stages.find((option) => option.value === draft.stage)}
              onChange={(option) => {
                if (!Array.isArray(option)) setDraft({ ...draft, stage: String(option.value) })
              }}
            />
          </label>
          <label className={s.field}>
            {t('mcp_insights.result')}
            <Select
              className={s.select}
              options={results}
              value={results.find((option) => option.value === draft.result)}
              onChange={(option) => {
                if (!Array.isArray(option)) setDraft({ ...draft, result: String(option.value) })
              }}
            />
          </label>
        </>
      )}
      <Button ghost size='small' onClick={apply}>
        {t('mcp_insights.apply')}
      </Button>
    </FilterTray>
  )
}
