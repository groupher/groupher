export default function useSalon() {
  return {
    wrapper: 'column w-full gap-8 mt-6 pb-10',
    section: 'column w-full min-w-0 gap-4 border-b border-divider pb-6',
    header: 'row-between flex-wrap gap-3',
    title: 'text-base font-medium text-title',
    link: 'text-xs text-digest transition-colors hover:text-title',
    metrics: 'grid grid-cols-2 gap-4 sm:grid-cols-3',
    metric: 'column gap-1',
    label: 'text-xs text-digest',
    value: 'text-xl text-title',
    list: 'column gap-3',
    finding: 'row-between min-w-0 gap-4 text-sm text-title transition-colors hover:text-primary',
    findingTitle: 'min-w-0 truncate',
    note: 'text-xs text-digest',
    detectors: 'column gap-2',
    detector: 'flex flex-wrap gap-x-4 gap-y-1 text-xs text-digest',
    filters: 'row-center flex-wrap gap-3',
    input: 'h-8 rounded-sm py-0 text-xs',
    inputWidth: 'w-36',
  }
}
