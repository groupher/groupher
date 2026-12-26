/** 受管 run 同时作为社区 slug，保留 96 位随机量及不超过 30 字符的长度。 */
export function isSystemRun(value: unknown): value is string {
  return typeof value === 'string' && /^sys-[a-f0-9]{24}$/.test(value)
}
