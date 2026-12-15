import * as Icon from '@groupher/icons/site'
import type { TIconProps } from '@groupher/icons/types'

export const DSB_MENU_ICONS = {
  overview: Icon.ChartBar,
  basicInfo: Icon.Info,
  seo: Icon.MagnifyingGlass,
  threads: Icon.ChatsCircle,
  appearance: Icon.Palette,
  alias: Icon.TextAa,
  admins: Icon.ShieldCheck,
  header: Icon.AlignTopSimple,
  footer: Icon.AlignBottomSimple,
  communities: Icon.UsersThree,
  tags: Icon.Tag,
  posts: Icon.Article,
  kanban: Icon.Kanban,
  changelog: Icon.ListChecks,
  docs: Icon.BookOpenText,
  broadcast: Icon.Megaphone,
  blackhouse: Icon.Lock,
  rss: Icon.Rss,
  importExport: Icon.ArrowsDownUp,
  trend: Icon.TrendUp,
  log: Icon.ListBullets,
  domain: Icon.Globe,
  thirdParty: Icon.Plugs,
  widgets: Icon.SquaresFour,
  analysis: Icon.ChartLineUp,
  layout: Icon.Layout,
  cover: Icon.BookOpenText,
  editor: Icon.NotePencil,
  faq: Icon.Question,
  gitSync: Icon.GitBranch,
  secureDomain: Icon.ShieldCheck,
  import: Icon.DownloadSimple,
  backup: Icon.Database,
  content: Icon.Stack,
  behavior: Icon.CursorClick,
  trash: Icon.Delete,
  sidebar: Icon.SidebarSimple,
} as const

export type TDsbMenuIcon = keyof typeof DSB_MENU_ICONS

type TProps = TIconProps & {
  type: TDsbMenuIcon
}

export default function DsbMenuIcon({ type, ...props }: TProps) {
  const Icon = DSB_MENU_ICONS[type]

  return <Icon {...props} />
}
