export default function useSalon() {
  return {
    section: 'space-y-4 p-6',
    controls: 'flex flex-wrap items-end gap-3',
    input: 'border-divider rounded border px-2 py-1',
    list: 'space-y-2 py-2',
    row: 'w-full rounded px-2 py-2 text-left hover:bg-neutral-100 dark:hover:bg-neutral-800',
    text: 'text-sm text-neutral-500',
    raw: 'max-w-full overflow-x-auto text-xs',
    buttons: 'flex gap-3 text-sm',
  }
}
