export default function useSalon() {
  return {
    section: 'column gap-5 p-6',
    controls: 'flex flex-wrap items-center gap-4',
    input:
      'rounded-md border border-neutral-300 bg-transparent px-3 py-2 text-sm dark:border-neutral-700',
    list: 'divide-y divide-neutral-200 border-y border-neutral-200 dark:divide-neutral-800 dark:border-neutral-800',
    row: 'flex w-full flex-wrap items-center justify-between gap-3 py-4 text-left',
    muted: 'text-sm text-neutral-500',
    heading: 'text-xl font-semibold',
    evidence: 'column gap-3 border-b border-neutral-200 py-4 dark:border-neutral-800',
  }
}
