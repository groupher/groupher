import { cn } from '~/css'

export default function useSalon({ embedded = false }: { embedded?: boolean } = {}) {
  return {
    wrapper: cn('column w-full min-w-0 gap-4 pb-10', !embedded && 'mt-6'),
    toolbar: 'row-between w-full flex-wrap items-end gap-4 border-b border-divider',
    tabs: 'min-w-0 -mb-px',
    actions: 'row-center flex-wrap gap-2 mb-1.5',
    input: 'h-8 rounded-sm py-0 text-xs placeholder:not-italic',
    date: 'w-36',
    search: 'w-48',
    list: 'column w-full divide-y divide-divider',
    row: 'w-full py-3 text-left',
    rowContent:
      'flex w-full min-w-0 flex-col items-start gap-2 text-left sm:flex-row sm:items-center sm:justify-between sm:gap-4',
    record: 'column min-w-0 items-start gap-1 text-left',
    title: 'max-w-full truncate text-sm text-title',
    digest: 'max-w-full truncate text-xs text-digest',
    meta: 'column shrink-0 items-end gap-1 text-xs text-digest',
    empty: 'rounded-sm border border-divider py-6 text-center text-sm text-digest',
    pagination: 'row-end gap-2 pt-3',
    metrics: 'grid grid-cols-2 gap-4 py-3 sm:grid-cols-4',
    metric: 'column gap-1',
    metricLabel: 'text-xs text-digest',
    metricValue: 'text-lg text-title',
    note: 'text-xs text-digest',
    chart: 'column gap-2 py-2',
    chartSvg: 'h-32 w-full overflow-visible',
    chartAxis: 'row-between text-xs text-digest',
  }
}
