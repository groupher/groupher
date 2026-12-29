export const VIEWS = ['post', 'kanban', 'changelog', 'doc'] as const
export type WidgetView = (typeof VIEWS)[number]

export type WidgetItem = {
  id: string
  innerId: number | null
  title: string
  summary: string | null
  url: string | null
  publishedAt: string | null
  group: string | null
  depth: number | null
}

export type WidgetContent = {
  view: WidgetView
  viewAllUrl: string
  items: WidgetItem[]
}

export type WidgetBootstrap = {
  community: { slug: string; title: string; logo: string | null }
  views: WidgetView[]
  content: WidgetContent | null
}
