import { html, nothing } from 'lit'

import type { WidgetContent, WidgetItem } from '../api/contract'
import { widgetCopy } from './copy'

/** Rich content stays on the community page. Widget entries contain plain text and absolute links. */
export function publicLink(value: string | null): string | undefined {
  if (!value) return
  try {
    const url = new URL(value)
    if (url.protocol === 'https:' || url.protocol === 'http:') return url.href
  } catch {
    return
  }
}

function row(item: WidgetItem, view: WidgetContent['view'], reply?: (item: WidgetItem) => void) {
  const url = publicLink(item.url)
  const published = item.publishedAt ? new Date(item.publishedAt) : null
  const depth = view === 'doc' ? Math.max(0, Math.min(3, item.depth ?? 0)) : 0
  const details = html`
    ${
      (view === 'changelog' || view === 'post') && published && Number.isFinite(published.getTime())
        ? html`<time datetime=${item.publishedAt!}
            >${published.toLocaleDateString(document.documentElement.lang || undefined, { dateStyle: 'medium' })}</time
          >`
        : nothing
    }
    <span class="item-title" dir="auto">${item.title}</span>
    ${item.summary && view !== 'doc' && view !== 'post' ? html`<span class="summary" dir="auto">${item.summary}</span>` : nothing}
  `
  return html`<li style=${`--depth:${depth}`}>
    ${
      url
        ? html`<a class="entry" href=${url} target="_blank" rel="noopener noreferrer"
            >${details}</a
          >`
        : html`<div class="entry">${details}</div>`
    }
    ${view === 'post' && reply && item.innerId ? html`<button @click=${() => reply(item)}>回复</button>` : nothing}
  </li>`
}

/** Render a bounded public list, grouping board tickets and preserving document indentation. */
export function renderContent(content: WidgetContent, reply?: (item: WidgetItem) => void) {
  const copy = widgetCopy()
  const groups = new Map<string, WidgetItem[]>()
  for (const item of content.items) {
    const key = content.view === 'kanban' ? item.group || '' : ''
    if (!groups.has(key)) groups.set(key, [])
    groups.get(key)!.push(item)
  }
  const more = publicLink(content.viewAllUrl)
  return html`
    ${!content.items.length ? html`<p class="notice">${copy.empty}</p>` : nothing}
    ${Array.from(
      groups,
      ([group, items]) => html`
        ${group ? html`<h3 class="group">${group === 'todo' || group === 'wip' || group === 'done' ? copy[group] : group}</h3>` : nothing}
        <ul class=${content.view === 'post' ? 'entries letters' : 'entries'}>
          ${items.map((item) => row(item, content.view, reply))}
        </ul>
      `,
    )}
    ${more && content.view !== 'post' ? html`<a class="more" href=${more} target="_blank" rel="noopener noreferrer">${copy.more} ↗</a>` : nothing}
  `
}
