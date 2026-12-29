/**
 * Region geometry is stored relative to the nearest stable subject container.
 * Anchors are resolved inside the same container, so list reordering cannot
 * silently re-associate a region with a different row.
 */
export function normalizationContainer(element: Element): Element {
  return (
    element.closest('[data-annotation-container]') ??
    element.closest('[data-groupher-object-key]') ??
    document.querySelector('main') ??
    document.body
  )
}

/** 为区域容器生成可恢复的稳定选择器。 */
export function selectorForContainer(container: Element): string {
  const objectKey = container.getAttribute('data-groupher-object-key')
  if (objectKey) return `[data-groupher-object-key="${CSS.escape(objectKey)}"]`
  const testId = container.getAttribute('data-testid')
  if (testId) return `[data-testid="${CSS.escape(testId)}"]`
  const annotation = container.getAttribute('data-annotation-container')
  if (annotation) return `[data-annotation-container="${CSS.escape(annotation)}"]`
  return ''
}

/** 安全查询已存储的区域容器选择器。 */
export function findContainer(selector: string): Element | null {
  if (!selector) return null
  try {
    return document.querySelector(selector)
  } catch {
    return null
  }
}
