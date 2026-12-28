import useInboxSalon from './inbox'

export default function useSalon() {
  const s = useInboxSalon()
  return {
    group: 'column gap-2',
    title: s.label,
    label: 'row items-center gap-2 text-sm',
    button: s.button,
    error: s.error,
    input: s.button + ' min-w-0 grow',
  }
}
