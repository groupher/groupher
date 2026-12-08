/** 保留根路径，仅去除一处尾部斜线，用于 Docs 路径比较。 */
export const normalizePath = (path?: string | null): string => {
  if (!path) return ''
  if (path === '/') return path

  return path.endsWith('/') ? path.slice(0, -1) : path
}
