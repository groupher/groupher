import FooterIcon from '@groupher/icons/site/AlignBottomSimple'
import HeaderIcon from '@groupher/icons/site/AlignTopSimple'
import ImportExportIcon from '@groupher/icons/site/ArrowsDownUp'
import PostsIcon from '@groupher/icons/site/Article'
import DocsIcon from '@groupher/icons/site/BookOpenText'
import OverviewIcon from '@groupher/icons/site/ChartBar'
import AnalysisIcon from '@groupher/icons/site/ChartLineUp'
import ThreadsIcon from '@groupher/icons/site/ChatsCircle'
import BehaviorIcon from '@groupher/icons/site/CursorClick'
import BackupIcon from '@groupher/icons/site/Database'
import TrashIcon from '@groupher/icons/site/Delete'
import ImportIcon from '@groupher/icons/site/DownloadSimple'
import GitSyncIcon from '@groupher/icons/site/GitBranch'
import DomainIcon from '@groupher/icons/site/Globe'
import BasicInfoIcon from '@groupher/icons/site/Info'
import KanbanIcon from '@groupher/icons/site/Kanban'
import LayoutIcon from '@groupher/icons/site/Layout'
import LogIcon from '@groupher/icons/site/ListBullets'
import ChangelogIcon from '@groupher/icons/site/ListChecks'
import BlackhouseIcon from '@groupher/icons/site/Lock'
import SEOIcon from '@groupher/icons/site/MagnifyingGlass'
import BroadcastIcon from '@groupher/icons/site/Megaphone'
import EditorIcon from '@groupher/icons/site/NotePencil'
import AppearanceIcon from '@groupher/icons/site/Palette'
import ThirdPartyIcon from '@groupher/icons/site/Plugs'
import FAQIcon from '@groupher/icons/site/Question'
import RSSIcon from '@groupher/icons/site/Rss'
import AdminsIcon from '@groupher/icons/site/ShieldCheck'
import SecureDomainIcon from '@groupher/icons/site/ShieldCheck'
import SidebarIcon from '@groupher/icons/site/SidebarSimple'
import WidgetsIcon from '@groupher/icons/site/SquaresFour'
import ContentIcon from '@groupher/icons/site/Stack'
import TagsIcon from '@groupher/icons/site/Tag'
import AliasIcon from '@groupher/icons/site/TextAa'
import TrendIcon from '@groupher/icons/site/TrendUp'
import CommunitiesIcon from '@groupher/icons/site/UsersThree'
import type { TIconProps } from '@groupher/icons/types'

export const DSB_MENU_ICONS = {
  overview: OverviewIcon,
  basicInfo: BasicInfoIcon,
  seo: SEOIcon,
  threads: ThreadsIcon,
  appearance: AppearanceIcon,
  alias: AliasIcon,
  admins: AdminsIcon,
  header: HeaderIcon,
  footer: FooterIcon,
  communities: CommunitiesIcon,
  tags: TagsIcon,
  posts: PostsIcon,
  kanban: KanbanIcon,
  changelog: ChangelogIcon,
  docs: DocsIcon,
  broadcast: BroadcastIcon,
  blackhouse: BlackhouseIcon,
  rss: RSSIcon,
  importExport: ImportExportIcon,
  trend: TrendIcon,
  log: LogIcon,
  domain: DomainIcon,
  thirdParty: ThirdPartyIcon,
  widgets: WidgetsIcon,
  analysis: AnalysisIcon,
  layout: LayoutIcon,
  cover: DocsIcon,
  editor: EditorIcon,
  faq: FAQIcon,
  gitSync: GitSyncIcon,
  secureDomain: SecureDomainIcon,
  import: ImportIcon,
  backup: BackupIcon,
  content: ContentIcon,
  behavior: BehaviorIcon,
  trash: TrashIcon,
  sidebar: SidebarIcon,
} as const

export type TDsbMenuIcon = keyof typeof DSB_MENU_ICONS

type TProps = TIconProps & {
  type: TDsbMenuIcon
}

export default function DsbMenuIcon({ type, ...props }: TProps) {
  const Icon = DSB_MENU_ICONS[type]

  return <Icon {...props} />
}
