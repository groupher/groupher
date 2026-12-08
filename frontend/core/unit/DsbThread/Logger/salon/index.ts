export default function useSalon() {
  return {
    wrapper: 'column w-full gap-6 p-6',
    filters: 'flex flex-wrap items-end gap-4',
    input:
      'rounded-lg border border-neutral-300 bg-transparent px-3 py-2 text-sm dark:border-neutral-700',
    table: 'w-full text-left text-sm',
    row: 'border-b border-neutral-200 dark:border-neutral-800',
    bars: 'flex h-40 items-end gap-1',
  }
}
