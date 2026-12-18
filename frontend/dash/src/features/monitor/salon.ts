export default function useSalon() {
  return {
    section: 'column w-full min-w-0 gap-4 pb-10 mt-6',
    controls: 'row-center flex-wrap gap-3',
    input: 'h-8 rounded-sm border border-divider px-2 py-1 text-xs',
    list: 'column w-full divide-y divide-divider',
    row: 'w-full py-3 text-left',
    rowContent:
      'flex w-full min-w-0 flex-col items-start gap-2 text-left sm:flex-row sm:items-center sm:justify-between sm:gap-4',
    record: 'column min-w-0 items-start gap-1 text-left',
    title: 'max-w-full truncate text-sm text-title',
    text: 'truncate text-xs text-digest',
    raw: 'max-w-full overflow-x-auto text-xs text-digest',
    buttons: 'row-end gap-2 pt-3',
    empty: 'rounded-sm border border-divider py-6 text-center text-sm text-digest',
    evidenceTitle: 'mt-6 mb-2 text-sm font-medium text-title',
    evidenceIdentity: 'min-w-0 max-w-full flex-1 whitespace-normal break-all text-left',
    evidenceTime: 'shrink-0 whitespace-normal text-xs text-digest',
  }
}
