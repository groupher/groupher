import { html, svg } from 'lit'

import type { DraftStore } from '../annotations/storage'

// Keep the Community lightbulb and bug artwork for these two categories.
// Inline SVG keeps the icons available in an embedded host with a restrictive img-src.
const categories = [
  {
    value: 'idea',
    label: '需求',
    icon: svg`<svg viewBox="0 0 36 36" aria-hidden="true">
      <path
        fill="#fbe0a1"
        d="M29 11.06c0 6.439-5 7.439-5 13.44 0 3.098-3.123 3.359-5.5 3.359-2.053 0-6.586-.779-6.586-3.361C11.914 18.5 7 17.5 7 11.06 7 5.029 12.285.14 18.083.14 23.883.14 29 5.029 29 11.06z"
      />
      <path
        fill="#CCD6DD"
        d="M22.167 32.5c0 .828-2.234 2.5-4.167 2.5-1.933 0-4.167-1.672-4.167-2.5 0-.828 2.233-.5 4.167-.5 1.933 0 4.167-.328 4.167.5z"
      />
      <path
        fill="#fffbf0"
        d="M22.707 10.293a.999.999 0 0 0-1.414 0L18 13.586l-3.293-3.293a.999.999 0 1 0-1.414 1.414L17 15.414V26a1 1 0 1 0 2 0V15.414l3.707-3.707a.999.999 0 0 0 0-1.414z"
      />

      <path fill="#99AAB5" d="M24 31a2 2 0 0 1-2 2h-8a2 2 0 0 1-2-2v-6h12v6z" />
      <path
        fill="#CCD6DD"
        d="M11.999 32a1 1 0 0 1-.163-1.986l12-2a.994.994 0 0 1 1.15.822.999.999 0 0 1-.822 1.15l-12 2a.927.927 0 0 1-.165.014zm0-4a1 1 0 0 1-.163-1.986l12-2a.995.995 0 0 1 1.15.822.999.999 0 0 1-.822 1.15l-12 2a.927.927 0 0 1-.165.014z"
      />
    </svg>`,
  },
  {
    value: 'bug',
    label: '故障',
    icon: svg`<svg viewBox="0 0 64 64" aria-hidden="true">
      <g fill="none">
        <g stroke="#979797" stroke-linecap="round" stroke-width="2">
          <path d="m44 15.184 7.615-1.366L55.556 9M46 25.184l7.615-1.366L57.556 19M49.866 31.143 57 39.242l4.852 1.214M22 15.184-7.615-1.366L10.444 9M20 25.184l-7.615-1.366L8.444 19M16.134 31.143 9 39.242l-4.852 1.214" />
        </g>
        <path
          fill="#E43535"
          d="M33 58c9.941 0 20-10.745 20-24S42.941 10 33 10 13 20.745 13 34s10.059 24 20 24Z"
        />
        <path
          fill="#595959"
          d="M33 25.005c2.587 0 12-5.691 12-9.005 0-3.314-5.373-6-12-6s-12 2.686-12 6 9.413 9.005 12 9.005Z"
        />
        <ellipse cx="33" cy="10" fill="#979797" rx="8" ry="2" />
        <path stroke="#595959" stroke-linecap="round" stroke-width="2" d="M33.023 57V24.502" />
        <g fill="#fff">
          <circle cx="44" cy="29" r="2" />
          <circle cx="42" cy="43" r="2" />
          <circle cx="27" cy="43" r="2" />
          <circle cx="20" cy="32" r="2" />
        </g>
      </g>
    </svg>`,
  },
  {
    value: 'discussion',
    label: '讨论',
    icon: svg`<svg viewBox="0 0 24 24" aria-hidden="true"><path fill="none" stroke="currentColor" stroke-width="1.8" stroke-linejoin="round" d="M20 11.5a8.5 8.5 0 0 1-12.2 7.7L3 20.5l1.4-4.6A8.5 8.5 0 1 1 20 11.5Z"/></svg>`,
  },
] as const

/** 渲染与 Community 对齐的帖子分类及整帖可见范围。 */
export function renderPostComposerOptions(store: DraftStore) {
  const { draft } = store
  const extra = draft.category === 'qa' || draft.category === 'other'
  const selectCategory = (value: string) => {
    draft.category = value
    store.touch()
    void store.flush()
  }
  return html`<div class="composer-options">
    <fieldset class="category-tabs" ?disabled=${!!draft.pendingPost}>
      <legend class="visually-hidden">反馈类型</legend>
      ${categories.map(
        ({ value, label, icon }) => html`
          <label class="category-tab">
            <input
              type="radio"
              name="post-category"
              value=${value}
              .checked=${draft.category === value}
              @change=${() => selectCategory(value)}
            />
            ${icon}${label}
          </label>
        `,
      )}
      <label
        class="category-more"
        data-active=${extra}
        title=${extra ? (draft.category === 'qa' ? '问答' : '其他') : '更多分类'}
      >
        <svg viewBox="0 0 24 24" aria-hidden="true">
          <circle cx="5" cy="12" r="1.8" />
          <circle cx="12" cy="12" r="1.8" />
          <circle cx="19" cy="12" r="1.8" />
        </svg>
        <select
          aria-label="更多分类"
          @change=${(event: Event) => selectCategory((event.currentTarget as HTMLSelectElement).value)}
        >
          <option value="" hidden disabled .selected=${!extra}>更多分类</option>
          <option value="qa" .selected=${draft.category === 'qa'}>问答</option>
          <option value="other" .selected=${draft.category === 'other'}>其他</option>
        </select>
      </label>
    </fieldset>
    <select
      aria-label="帖子可见范围"
      ?disabled=${!!draft.pendingPost}
      @change=${(event: Event) => {
        draft.visibility =
          (event.currentTarget as HTMLSelectElement).value === 'admins_only'
            ? 'admins_only'
            : 'public'
        store.touch()
        void store.flush()
      }}
    >
      <option value="public" .selected=${draft.visibility !== 'admins_only'}>公开</option>
      <option value="admins_only" .selected=${draft.visibility === 'admins_only'}>仅管理员</option>
    </select>
  </div>`
}
