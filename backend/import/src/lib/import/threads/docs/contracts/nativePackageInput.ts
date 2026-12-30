/**
 * 归档和导出请求共用的输入边界，错误携带阶段与字段位置。
 * 路径和字节 -> 限额与编码检查 -> JSON 值
 */
import { ARTIMENT_MAX_INPUT_BYTES } from '@groupher/publisher'

import { ContractError } from './decoder'

const MiB = 1024 * 1024
export const packageLimits = {
  compressed: 50 * MiB,
  expanded: 100 * MiB,
  files: 5000,
  file: 10 * MiB,
  body: ARTIMENT_MAX_INPUT_BYTES,
  depth: 32,
  nodes: 6000,
} as const

export class NativePackageError extends ContractError {
  constructor(
    readonly stage: 'archive' | 'schema' | 'semantic' | 'limit',
    readonly reason: string,
    path: string,
  ) {
    super(path, reason)
    this.name = 'NativePackageError'
  }
}

/** 以指定阶段、原因和字段位置抛出 NativePackageError，终止当前解析。 */
export const fail = (stage: NativePackageError['stage'], reason: string, path: string): never => {
  throw new NativePackageError(stage, reason, path)
}

/** 检查字符串是否包含 ASCII 控制字符或 DEL。 */
export const hasControl = (value: string) =>
  Array.from(value).some((char) => char.charCodeAt(0) < 32 || char.charCodeAt(0) === 127)

/** 仅接受不超过 1024 个字符的相对路径，拒绝空段、点段、反斜杠和盘符。 */
export const checkPath = (path: string, field: string, reason = '归档路径'): void => {
  if (path.length > 1024) fail('limit', '路径过长', field)
  if (
    !path ||
    /^[a-z]:/i.test(path) ||
    path.includes('\\') ||
    hasControl(path) ||
    path.split('/').some((part) => !part || part === '.' || part === '..')
  )
    fail(reason === '归档路径' ? 'archive' : 'schema', reason, field)
}

/** 严格解码 UTF-8，编码错误按归档错误报告文件位置。 */
export const decodeText = (bytes: Uint8Array, path: string): string => {
  try {
    return new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes)
  } catch {
    return fail('archive', '非法 UTF-8', path)
  }
}

/** 先验证 JSON 语法，再检查每层对象的重复键与嵌套深度，防止字段被覆盖。 */
export const parsePackageJson = (bytes: Uint8Array, path: string): unknown => {
  const text = decodeText(bytes, path)
  let value: unknown
  try {
    value = JSON.parse(text)
  } catch {
    return fail('archive', '非法 JSON', path)
  }
  const stack: (Set<string> | null)[] = []
  for (let i = 0; i < text.length; i++) {
    const ch = text[i]
    if (ch === '{' || ch === '[') {
      if (stack.length > 128) fail('limit', 'JSON 深度超限', path)
      stack.push(ch === '{' ? new Set() : null)
    } else if (ch === '}' || ch === ']') {
      stack.pop()
    } else if (ch === '"') {
      const start = i++
      while (text[i] !== '"') {
        if (text[i] === '\\') i++
        i++
      }
      const keys = stack.at(-1)
      if (!keys) continue
      let next = i + 1
      while (/\s/.test(text[next])) next++
      if (text[next] !== ':') continue
      const key = JSON.parse(text.slice(start, i + 1)) as string
      if (keys.has(key)) fail('archive', '重复 JSON 字段', path)
      if (['__proto__', 'constructor', 'prototype'].includes(key))
        fail('archive', '危险 JSON 字段', path)
      keys.add(key)
    }
  }
  return value
}
