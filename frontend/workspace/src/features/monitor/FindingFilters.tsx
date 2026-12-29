import useTrans from '~/hooks/useTrans'
import Select from '~/ui/Select'

import useSalon from './salon/finding_filters'
import type { ObservationSearch } from './search'

export default function FindingFilters({
  search,
  onSearch,
}: {
  search: ObservationSearch
  onSearch: (search: ObservationSearch) => void
}) {
  const s = useSalon()
  const { t } = useTrans()
  const sorts = [
    { value: 'RECENT', label: t('monitor.sortRecent') },
    { value: 'OCCURRENCES', label: t('monitor.occurrences') },
    { value: 'RATIO', label: t('monitor.sortRatio') },
  ]
  const states = [
    { value: 'OPEN', label: t('monitor.statusOpen') },
    { value: 'RESOLVED', label: t('monitor.statusResolved') },
    { value: 'IGNORED', label: t('monitor.statusIgnored') },
  ]
  return (
    <div className={s.wrapper}>
      <label className={s.field}>
        {t('monitor.sort')}
        <Select
          className={s.select}
          options={sorts}
          value={sorts.find((item) => item.value === (search.findingSort ?? 'RECENT'))}
          onChange={(option) => {
            if (!Array.isArray(option))
              onSearch({
                ...search,
                findingSort:
                  option.value === 'OCCURRENCES' || option.value === 'RATIO'
                    ? option.value
                    : 'RECENT',
                cursor: undefined,
              })
          }}
        />
      </label>
      <label className={s.field}>
        {t('monitor.disposition')}
        <Select
          className={s.select}
          options={states}
          value={states.find((item) => item.value === (search.findingStatus ?? 'OPEN'))}
          onChange={(option) => {
            if (!Array.isArray(option))
              onSearch({
                ...search,
                findingStatus:
                  option.value === 'RESOLVED' || option.value === 'IGNORED' ? option.value : 'OPEN',
                cursor: undefined,
                period: undefined,
              })
          }}
        />
      </label>
      <label className={s.field}>
        {t('monitor.activityScope')}
        <Select
          className={s.select}
          options={[
            { value: 'active', label: t('monitor.activeOnly') },
            { value: 'all', label: t('monitor.includeHistory') },
          ]}
          value={{
            value: search.history ? 'all' : 'active',
            label: t(search.history ? 'monitor.includeHistory' : 'monitor.activeOnly'),
          }}
          onChange={(option) => {
            if (!Array.isArray(option))
              onSearch({
                ...search,
                history: option.value === 'all',
                cursor: undefined,
                period: undefined,
              })
          }}
        />
      </label>
    </div>
  )
}
