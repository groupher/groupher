import { svg } from 'lit'

const paths = {
  post: 'M4 4h16v12H9l-5 4z M8 8h8 M8 12h5',
  kanban: 'M4 4h6v16H4z M14 4h6v10h-6z',
  changelog: 'M4 10v5h4l11 4V5L8 10z M7 15l2 5h3l-2-5',
  doc: 'M5 3h10l4 4v14H5z M14 3v5h5 M8 12h7 M8 16h6',
  expand: 'M14 4h6v6 M20 4l-6 6 M10 20H4v-6 M4 20l6-6',
  reduce: 'M20 4l-6 6 M14 4v6h6 M4 20l6-6 M10 20v-6H4',
  close: 'M6 6l12 12 M18 6L6 18',
}

/** Draw the small inline glyph used by panel actions and bottom navigation. */
export function icon(name: keyof typeof paths) {
  return svg`<svg viewBox="0 0 24 24" aria-hidden="true" focusable="false"><path d=${paths[name]}/></svg>`
}
