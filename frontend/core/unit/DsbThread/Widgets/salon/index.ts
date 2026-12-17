import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, fg, br, bg } = useTwBelt()

  return {
    wrapper: 'column w-10/12 pl-7',
    section: 'column my-5 max-w-2xl gap-4',
    form: 'column gap-3',
    field: 'column gap-1 font-medium',
    hint: cn('text-sm', fg('digest')),
    input: cn('block w-full rounded border p-2', br('divider')),
    check: 'row-center gap-2',
    code: cn('w-full overflow-auto rounded-md p-3 text-sm', bg('sandBox')),
    appearancePreview: 'flex items-end gap-3 rounded-xl bg-sandBox p-4',
    previewPanel: 'min-w-0 flex-1 overflow-hidden rounded-xl shadow-md',
    previewWallpaper: 'bg-cover bg-center p-4 font-semibold text-white',
    previewContent: 'p-4 text-sm',
    previewTab: 'border-t border-divider px-4 py-2 text-sm font-semibold',
    previewLauncher: 'grid size-12 shrink-0 place-items-center rounded-full shadow-md',
    actions: 'row-center gap-3',
  }
}
