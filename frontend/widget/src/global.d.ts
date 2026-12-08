import type { WidgetInstallation, WidgetRuntime } from './loader/install'

declare global {
  const __WIDGET_RUNTIME_ASSET_PATH__: string
  interface Window {
    __groupherWidgetLoaderState?: WidgetInstallation
    __groupherWidgetCreateRuntime?: (
      endpoint: URL,
      root: ShadowRoot,
      wallpaper: string,
    ) => WidgetRuntime
  }
}
export {}
