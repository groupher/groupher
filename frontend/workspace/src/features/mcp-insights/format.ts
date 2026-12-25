/** 按界面语言显示 UTC 时间。 */
export function utcTime(value: string, locale: string) {
  return new Intl.DateTimeFormat(locale, {
    timeZone: 'UTC',
    dateStyle: 'short',
    timeStyle: 'medium',
  }).format(new Date(value))
}

/** 将 Detector 保存的百万分比显示为百分比。 */
export function ratio(ppm: number, locale: string) {
  return new Intl.NumberFormat(locale, { style: 'percent', maximumFractionDigits: 2 }).format(
    ppm / 1_000_000,
  )
}

/** 从公开检测指标中读取一个可显示的有限数值。 */
export function metric(metrics: unknown, name: string) {
  if (!metrics || typeof metrics !== 'object') return undefined
  const value = (metrics as Record<string, unknown>)[name]
  return typeof value === 'number' && Number.isFinite(value) ? value : undefined
}
