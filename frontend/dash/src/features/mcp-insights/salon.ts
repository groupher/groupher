export default function useSalon() {
  return {
    shell: 'mx-auto w-full max-w-5xl px-5 py-8',
    heading: 'text-xl font-semibold',
    title: 'text-base font-semibold',
    tabs: 'mt-5 flex flex-wrap gap-5 border-b border-divider pb-2 text-sm',
    activeTab: 'font-semibold',
    text: 'text-sm text-digest',
    error: 'text-sm text-red-600',
    controls: 'flex flex-wrap items-end gap-3',
    label: 'grid gap-1 text-xs text-digest',
    input: 'min-h-8 w-full rounded border border-divider bg-transparent px-2 text-sm text-primary',
    button: 'min-h-8 rounded border border-divider px-3 text-sm disabled:opacity-50',
    link: 'text-sm underline underline-offset-4',
    list: 'divide-y divide-divider rounded-lg border border-divider',
    listItem: 'flex w-full flex-wrap items-start justify-between gap-3 p-4 text-left',
    section: 'space-y-4 py-5',
    facts: 'grid gap-3 rounded-lg border border-divider p-4 text-sm sm:grid-cols-2',
    fact: 'min-w-0 break-words',
    labelMuted: 'mb-0.5 text-xs text-digest',
    code: 'border-divider mt-2 overflow-x-auto whitespace-pre-wrap break-words rounded-lg border p-4 text-xs',
  }
}
