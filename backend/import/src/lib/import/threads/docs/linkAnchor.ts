/**
 * 导航和正文链接共用锚点规则。片段保留原始编码，独立于目标身份。
 * 链接片段 -> 字符检查 -> 锚点判定
 */
/**
 * 仅接受不含井号、空白、反斜杠和控制字符的非空片段。
 * @example
 * validAnchor('setup') // true
 */
export const validAnchor = (value: unknown): value is string =>
  typeof value === 'string' &&
  value.length > 0 &&
  !/[\\\s#]/.test(value) &&
  !Array.from(value).some((char) => char.charCodeAt(0) < 32 || char.charCodeAt(0) === 127)
