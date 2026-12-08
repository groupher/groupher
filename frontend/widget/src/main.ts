import { GroupherWidgetElement, GROUPHER_WIDGET_TAG } from './element/GroupherWidget'

if (!customElements.get(GROUPHER_WIDGET_TAG)) {
  customElements.define(GROUPHER_WIDGET_TAG, GroupherWidgetElement)
}

window.__groupherWidgetCreateRuntime = (endpoint, root) => {
  const widget = document.createElement(GROUPHER_WIDGET_TAG) as GroupherWidgetElement
  widget.endpoint = endpoint
  root.append(widget)
  return { toggle: (trigger) => widget.togglePanel(trigger), dispose: () => widget.remove() }
}
