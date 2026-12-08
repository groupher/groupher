import { GroupherWidgetElement, GROUPHER_WIDGET_TAG } from './element/GroupherWidget'

if (!customElements.get(GROUPHER_WIDGET_TAG)) {
  customElements.define(GROUPHER_WIDGET_TAG, GroupherWidgetElement)
}

window.__groupherWidgetCreateRuntime = (endpoint, root, wallpaper) => {
  const widget = document.createElement(GROUPHER_WIDGET_TAG) as GroupherWidgetElement
  widget.endpoint = endpoint
  widget.wallpaper = wallpaper
  root.append(widget)
  return { toggle: (trigger) => widget.togglePanel(trigger), dispose: () => widget.remove() }
}
