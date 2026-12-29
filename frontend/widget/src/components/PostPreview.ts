import { html, nothing, type TemplateResult } from 'lit'

import type { DraftStore } from '../annotations/storage'
import type { Annotation, DraftAttachment } from '../annotations/types'

function renderVisibility(
  store: DraftStore,
  item: Annotation | DraftAttachment,
  label: string,
  publishing: boolean,
) {
  return html`<label class="item-visibility">
    <span>${label}</span>
    <select
      aria-label=${label + '可见范围'}
      ?disabled=${publishing || !!store.draft.pendingPost}
      @change=${(event: Event) => {
        item.visibility =
          (event.currentTarget as HTMLSelectElement).value === 'admins_only'
            ? 'admins_only'
            : 'inherit'
        store.touch()
        void store.flush()
      }}
    >
      <option value="inherit" .selected=${item.visibility !== 'admins_only'}>随帖子可见</option>
      <option value="admins_only" .selected=${item.visibility === 'admins_only'}>
        仅管理员可见
      </option>
    </select></label
  >`
}

/** 展示提交前的正文、条目权限和发送操作。 */
export function renderPostPreview(
  store: DraftStore,
  cards: TemplateResult | typeof nothing,
  publishing: boolean,
  status: string,
  edit: () => void,
  publish: () => void,
) {
  const draft = store.draft
  return html`<div class="preview-card" data-preview>
    <div class="preview-head">
      <span>预览反馈</span>
    </div>
    ${draft.title ? html`<h3 class="preview-title">${draft.title}</h3>` : nothing}
    <p class="preview-body">${draft.body.trim() || '（无正文）'}</p>
    ${cards}
    ${draft.annotations.map((item, index) => renderVisibility(store, item, '标注 ' + (index + 1), publishing))}
    ${draft.attachments.map((file) => renderVisibility(store, file, file.name, publishing))}
    ${draft.pendingPost ? html`<p>投稿尚未确认，内容已锁定。重试将发送原内容。</p>` : nothing}
    <div class="preview-actions">
      <button ?disabled=${publishing} class="preview-back" @click=${edit}>返回编辑</button>
      <button class="publish-post" ?disabled=${publishing} @click=${publish}>
        ${publishing ? '正在发送…' : '发送到社区'}
      </button>
    </div>
    <p class="preview-note" role="status">${status || '预览保存在当前浏览器。'}</p>
  </div>`
}
