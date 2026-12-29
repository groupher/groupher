const ANNOTATION_AUTHOR_COLORS = ['#2f6fed', '#b45309', '#047857', '#7c3aed', '#be123c', '#0e7490']

/** 将公开作者键稳定映射到标注展示色。 */
export function annotationAuthorColor(id: string): string {
  let hash = 0
  for (let index = 0; index < id.length; index += 1) hash = (hash * 31 + id.charCodeAt(index)) >>> 0
  return ANNOTATION_AUTHOR_COLORS[hash % ANNOTATION_AUTHOR_COLORS.length]
}
