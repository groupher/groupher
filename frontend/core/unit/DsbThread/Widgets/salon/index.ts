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
    actions: 'row-center gap-3',
  }
}
