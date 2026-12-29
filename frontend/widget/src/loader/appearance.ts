export type Appearance = {
  theme: 'system' | 'light' | 'dark'
  wallpaper: string
  accentLight: string
  accentDark: string
  inkLight: string
  inkDark: string
}

/** Applies the public appearance before the launcher is inserted into the document. */
export function applyAppearance(host: HTMLElement, appearance: Appearance) {
  host.style.colorScheme = appearance.theme === 'system' ? 'light dark' : appearance.theme
  host.style.setProperty(
    '--groupher-widget-accent',
    `light-dark(${appearance.accentLight}, ${appearance.accentDark})`,
  )
  host.style.setProperty(
    '--groupher-widget-launcher-ink',
    `light-dark(${appearance.inkLight}, ${appearance.inkDark})`,
  )
}
