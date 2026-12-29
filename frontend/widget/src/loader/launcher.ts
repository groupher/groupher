import chatSvg from '@groupher/icons/svg/site/ChatCircleText.svg?raw'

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
  button.innerHTML = chatSvg
  root.append(style, button)
  return { host, root, button }
}
