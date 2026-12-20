export default function useSalon() {
  return {
    wrapper: 'column w-full gap-3',
    lookup: 'flex flex-wrap items-end gap-2',
    chips: 'row-center flex-wrap gap-2',
    toggle:
      'row-center cursor-pointer gap-2 rounded-md px-3 py-1 text-xs text-digest hover:bg-hoverBg',
    chip: 'max-w-64',
    chipText: 'truncate text-xs text-digest',
    controls: 'flex w-full flex-wrap items-end gap-3 border-b border-divider pb-4',
    field: 'column min-w-0 gap-1 text-xs text-digest',
    input: 'h-8 rounded-sm py-0 text-xs placeholder:not-italic',
    width: 'w-40',
    select: 'w-44',
    note: 'text-xs text-digest',
  }
}
