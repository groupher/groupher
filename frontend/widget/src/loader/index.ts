import { installWidget } from './install'

if (document.currentScript instanceof HTMLScriptElement) {
  installWidget(document.currentScript, __WIDGET_RUNTIME_ASSET_PATH__)
}
