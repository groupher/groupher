import type { WidgetBootstrap, WidgetContent, WidgetView } from './contract'

const operations = {
  post: ['WidgetPostList', 'widgetPostList'],
  kanban: ['WidgetKanban', 'widgetKanban'],
  changelog: ['WidgetChangelog', 'widgetChangelog'],
  doc: ['WidgetDocTree', 'widgetDocTree'],
} as const

async function request<T>(
  endpoint: URL,
  operation: string,
  field: string,
  signal: AbortSignal,
): Promise<T> {
  const response = await fetch(endpoint, {
    method: 'POST',
    credentials: 'omit',
    referrerPolicy: 'origin',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ operation, variables: {} }),
    signal,
  })

  if (!response.ok) throw new Error('Content unavailable.')
  const payload = await response.json()
  if (payload.errors?.length || !payload.data?.[field]) throw new Error('Content unavailable.')
  return payload.data[field] as T
}

/** Fetch community identity, enabled tabs and first-view content in one anonymous request. */
export const bootstrap = (endpoint: URL, signal: AbortSignal): Promise<WidgetBootstrap> =>
  request(endpoint, 'WidgetBootstrap', 'widgetBootstrap', signal)

/** Dispatch the registered public read for an enabled tab on first selection. */
export const readView = (
  endpoint: URL,
  view: WidgetView,
  signal: AbortSignal,
): Promise<WidgetContent> => request(endpoint, operations[view][0], operations[view][1], signal)
