export default function useSalon() {
  return {
    wrapper: 'flex flex-col gap-3',
    option: 'row-center gap-2',
    input: 'min-w-0 flex-1 rounded border px-2 py-1',
    submit: 'rounded border px-3 py-2 disabled:opacity-50',
    keyword: 'min-w-0 flex-1 break-words',
  }
}
