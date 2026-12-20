export const productTypes = [
  ['FEEDBACK_POST', 'product_feedback_post'],
  ['ROADMAP', 'product_roadmap'],
  ['CHANGELOG', 'product_changelog'],
] as const

export type ProductType = (typeof productTypes)[number][0]

const workspaceHost = /^ws\.(groupher(?:-[a-z0-9]+(?:-[a-z0-9]+)*)?\.localhost|groupher\.com)$/

/** 将公开内容定位到 Community，将 Roadmap 工单留在 Workspace。 */
export function productHref(
  href: string | null | undefined,
  productType: ProductType,
  origin: string,
) {
  if (href?.startsWith('https://')) return href
  if (!href || !/^\/(?![/\\])/.test(href)) return undefined
  if (productType === 'ROADMAP') return href

  const host = workspaceHost.exec(new URL(origin).hostname)?.[1] ?? 'groupher.com'
  return new URL(href, `https://${host}`).href
}
