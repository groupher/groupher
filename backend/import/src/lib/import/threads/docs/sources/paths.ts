/**
 * 统一导航和正文引用的路径检查。
 * 来源路径或链接 -> 仓库路径或外部 URL 校验 -> 定位结果
 */
import path from 'node:path'

import { ContractError, repositoryRoot } from '../contracts'

const control = (value: string) =>
  [...value].some((char) => char.charCodeAt(0) < 32 || char.charCodeAt(0) === 127)

/** 归档文件和配置根必须使用规范的仓库相对路径。 */
export function sourcePath(value: string): string {
  if (control(value) || /[%?#]/.test(value) || value === '.') {
    throw new ContractError('sourcePath', 'invalid repository path')
  }
  return repositoryRoot(value, 'sourcePath')
}

/** 解析站内路径时允许正常的父目录链接，但不允许越过文档根。 */
export function localPath(base: string, href: string): string {
  const value = decodeURIComponent(href)
  if (
    control(value) ||
    /[\\%?#]/.test(value) ||
    value.startsWith('//') ||
    /^[a-z][\w+.-]*:/i.test(value)
  ) {
    throw new ContractError('href', 'invalid local URL')
  }
  const relative = value.startsWith('/') ? value.slice(1) : path.posix.join(base, value)
  const result = path.posix.normalize(relative).replace(/\/$/, '')
  return repositoryRoot(result || '.', 'href')
}

/**
 * 非 HTTP(S) 链接返回 false。HTTP(S) 地址通过校验后返回 true，含凭据或非法字符时抛错。
 * @example
 * externalLink('https://example.org/docs') // true
 */
export function externalLink(href: string): boolean {
  if (!/^https?:\/\//i.test(href)) return false
  const url = new URL(href)
  if (url.username || url.password || control(href) || /[ \\]/.test(href)) {
    throw new ContractError('href', 'invalid external URL')
  }
  return true
}
