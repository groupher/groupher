import useTheme from '~/hooks/useTheme'
import useTwBelt from '~/hooks/useTwBelt'

export { cn } from '~/css'

type TProps = {
  fold: boolean
}

export default function useSalon({ fold }: TProps) {
  const { isLightTheme } = useTheme()
  const { cn, fill, fg, bg, primary, vividDark, hover } = useTwBelt()

  return {
    wrapper: 'column shrink-0',
    folder: 'row-between group h-8 shrink-0',
    folderLink: cn('row-center h-full grow text-left no-underline', fg('digest')),
    foldBtn: cn('align-both size-5 shrink-0 pointer rounded-md', hover('bg')),
    iconBox: 'align-both size-5',
    title: cn('text-sm grow ml-2 mr-1 bold text-left', fg('digest'), 'dark:brightness-110'),
    arrowIcon: cn(
      'size-4 group-smoky-65 trans-all-200',
      !fold ? '-rotate-90' : 'rotate-180',
      fill('digest'),
    ),
    menu: 'column ml-1.5 border-l border-transparent sexy-border-50',
    item: cn(
      'row-center relative h-8 w-full shrink-0 rounded-lg overflow-hidden no-underline text-left text-sm pr-1 pl-5',
      `hover:${bg('hoverBg')}`,
      fg('digest'),
    ),
    itemActive: cn(
      'rounded-tl-none rounded-bl-none',
      isLightTheme && 'bold-sm',
      primary('fg'),
      vividDark(),
    ),
    itemActiveBg: cn('absolute inset-0 rounded-lg rounded-tl-none rounded-bl-none', bg('hoverBg')),
    itemActiveBar: cn('absolute -left-0.5 top-2 w-1 h-4 rounded opacity-80', primary('bg')),
    itemLabel: 'relative z-10',
    menuIcon: cn('size-3.5', fill('digest')),
  }
}
