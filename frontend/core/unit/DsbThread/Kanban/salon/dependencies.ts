/** Styles the workbench dependency list and endpoint selectors. */
export default function useSalon() {
  return {
    panel: 'border-divider space-y-3 rounded-xl border p-4',
    form: 'flex flex-wrap items-end gap-3',
    label: 'flex flex-col gap-1 text-sm',
    control: 'border-divider rounded-md border px-2 py-1 text-sm',
    item: 'flex flex-wrap items-center gap-2 text-sm',
    hint: 'text-digest text-sm',
  }
}
