import closeSvg from '@groupher/icons/svg/site/Close.svg?raw'

import { GroupherWidgetElement, GROUPHER_WIDGET_TAG } from './element/GroupherWidget'

if (!customElements.get(GROUPHER_WIDGET_TAG)) {
  customElements.define(GROUPHER_WIDGET_TAG, GroupherWidgetElement)
}

window.__groupherWidgetCreateRuntime = (endpoint, root, wallpaper, context) => {
  const widget = document.createElement(GROUPHER_WIDGET_TAG) as GroupherWidgetElement
  widget.endpoint = endpoint
  widget.wallpaper = wallpaper
  widget.setPageContext(context ?? null)
  root.querySelector('button')?.insertAdjacentHTML('beforeend', closeSvg)
  root.append(widget)
  return {
    locate: (trigger, ref) => widget.locate(trigger, ref),
    toggle: (trigger) => widget.togglePanel(trigger),
    dispose: () => widget.remove(),
    updateContext: (next) => widget.setPageContext(next),
  }
}
