import { applyAppearance, type Appearance } from './appearance'

import launcherStyles from '../salon/launcher.css?inline'

/** Mounts the standalone trigger before the panel runtime is downloaded. */
export function createLauncher(nonce: string, appearance: Appearance) {
  const host = document.createElement('groupher-widget-host')
  applyAppearance(host, appearance)
  const root = host.attachShadow({ mode: 'open' })
  const style = document.createElement('style')
  if (nonce) style.nonce = nonce
  style.textContent = launcherStyles
  const button = document.createElement('button')
  const label = /^zh/i.test(document.documentElement.lang || navigator.language)
    ? '社区动态'
    : 'Community updates'
  button.type = 'button'
  button.setAttribute('aria-label', label)
  button.setAttribute('aria-haspopup', 'dialog')
  button.setAttribute('aria-expanded', 'false')
  button.innerHTML = `
    <svg aria-hidden="true" viewBox="0 0 24 24"><path d="M4 5h16v11H10l-5 4v-4H4zM8 9h8m-8 3h5"/></svg>
    <svg aria-hidden="true" viewBox="0 0 24 24"><path d="m6 9 6 6 6-6"/></svg>
  `
  root.append(style, button)
  return { host, root, button }
}
