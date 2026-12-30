import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, fg, primary, hover } = useTwBelt()

  return {
    wrapper: cn('space-y-3 p-6 text-sm leading-6', fg('digest')),
    title: cn('text-lg font-semibold', fg('title')),
    warning: 'font-semibold text-red-500',
    locations: 'max-h-48 overflow-y-auto break-words',
    actions: 'row-center justify-end gap-3 pt-2',
    cancel: cn('button-reset rounded-lg px-3 py-1.5', hover('box')),
    confirm: cn('button-reset rounded-lg px-3 py-1.5', primary('bg'), fg('button.fg')),
  }
}
