import { html, nothing } from 'lit'

import type { Annotation } from '../annotations/types'

/** 在 Widget 内显示当前标注的局部截图。 */
export function renderScreenshot(
  item: Annotation,
  index: number,
  onMask?: (event: PointerEvent) => void,
) {
  return item.screenshot.dataUrl
    ? html`<div class="draft-shot">
        <img
          src=${item.screenshot.dataUrl}
          alt="标注截图"
          draggable="false"
          class=${onMask ? 'mask-active' : ''}
          @pointerdown=${onMask ?? nothing}
          @pointerup=${onMask ?? nothing}
          @pointercancel=${onMask ?? nothing}
        />
        ${
          item.screenshot.inner
            ? html`<span
                class=${item.type === 'point' ? 'shot-point' : 'shot-region'}
                style=${`left:${100 * item.screenshot.inner.x}%;top:${100 * item.screenshot.inner.y}%;width:${100 * item.screenshot.inner.width}%;height:${100 * item.screenshot.inner.height}%`}
                aria-hidden="true"
                >${item.type === 'point' ? index + 1 : nothing}</span
              >`
            : nothing
        }
      </div>`
    : html`<span class="draft-muted"
        >${item.screenshot.status === 'pending' ? '截图中' : '无截图'}</span
      >`
}
