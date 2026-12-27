import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, fg } = useTwBelt()
  return {
    dialog: cn('p-6 text-sm', fg('digest')),
    title: cn('mb-5 text-lg bold-sm', fg('title')),
    actions: 'row-center mt-6 gap-2',
  }
}
