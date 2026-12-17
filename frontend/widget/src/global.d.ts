import type { WidgetInstallation, WidgetPageContext, WidgetRuntime } from './loader/install'

declare global {
  const __WIDGET_RUNTIME_ASSET_PATH__: string
  interface Window {
    __groupherWidgetLoaderState?: WidgetInstallation
    __groupherWidgetCreateRuntime?: (
      endpoint: URL,
      root: ShadowRoot,
      wallpaper: string,
      context?: WidgetPageContext | null,
    ) => WidgetRuntime
    GroupherWidget?: (command: string, payload?: unknown) => void
    __GROUPHER_ANNOTATION_SAMPLES__?: unknown[]
    __GROUPHER_WIDGET_DISABLE_CAPTURE__?: boolean
  }
}
export {}
