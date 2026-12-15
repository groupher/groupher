import chatSvg from '@groupher/icons/svg/site/ChatCircle.svg?raw'
import closeSvg from '@groupher/icons/svg/site/Close.svg?raw'
import { html, type TemplateResult } from 'lit'
import { guard } from 'lit/directives/guard.js'

type LauncherProps = {
  open: boolean
  onToggle: () => void
}

// Only the validated SVG modules above are passed to this HTML parser.
const launcherIcons = (close: string, chat: string) => {
  const template = document.createElement('template')
  template.innerHTML = `<span class="widget-launcher__icon">${close}</span><span class="widget-launcher__icon">${chat}</span>`
  return template.content
}

const icons = launcherIcons(closeSvg, chatSvg)

/**
 * Render the persistent launcher that toggles the Widget panel.
 */
export const renderLauncher = ({ open, onToggle }: LauncherProps): TemplateResult => html`
  <button
    class="widget-launcher fixed right-6 bottom-6 grid size-12 place-items-center rounded-full bg-slate-950 text-white shadow-xl"
    type="button"
    aria-expanded=${String(open)}
    aria-label=${open ? 'Close Groupher Widget' : 'Open Groupher Widget'}
    @click=${onToggle}
  >
    ${guard([], () => icons.cloneNode(true))}
  </button>
`
