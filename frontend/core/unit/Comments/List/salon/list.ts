import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, br } = useTwBelt()

  return {
    wrapper: 'relative',
    retry: 'text-accent ml-12 text-sm hover:underline disabled:opacity-50',
    discard: 'text-digest ml-8 text-sm hover:underline',
    mentions: 'text-accent ml-12 text-sm hover:underline',
    indentLine: cn(
      'absolute top-14 bottom-4 left-0 w-5 ml-2.5 border-l border-b rounded-bl-xl',
      br('outline'),
      `hover:${br('digest')}`,
    ),
  }
}
