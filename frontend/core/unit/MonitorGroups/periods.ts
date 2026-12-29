/** 将浏览器本地自然日格式化成路由可保存的日期。 */
export function localDay(day = new Date()) {
  return [
    day.getFullYear(),
    String(day.getMonth() + 1).padStart(2, '0'),
    String(day.getDate()).padStart(2, '0'),
  ].join('-')
}

/** 校验日期字符串并拒绝 JavaScript 自动滚动的日期。 */
export function validDay(value: unknown) {
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return undefined
  const day = new Date(`${value}T00:00:00`)
  return Number.isFinite(day.getTime()) && localDay(day) === value ? value : undefined
}

/** 使用浏览器时区将自然日零点和天数偏移转换成 UTC。 */
export function localDayBoundary(day: string, offset = 0) {
  const [year, month, date] = day.split('-').map(Number)
  const value = new Date(year, month - 1, date + offset)
  return value.toISOString()
}

/** 计算今天、昨天、过去 7 天和过去 30 天的互斥边界。 */
export function monitorPeriods(day: string) {
  return {
    tomorrow: localDayBoundary(day, 1),
    today: localDayBoundary(day),
    yesterday: localDayBoundary(day, -1),
    week: localDayBoundary(day, -6),
    month: localDayBoundary(day, -29),
  }
}

/** 对照同一组 UTC 边界确定事件所属的发生日期组。 */
export function occurrencePeriod(value: string, periods: ReturnType<typeof monitorPeriods>) {
  const time = Date.parse(value)
  if (time >= Date.parse(periods.today)) return 'TODAY'
  if (time >= Date.parse(periods.yesterday)) return 'YESTERDAY'
  if (time >= Date.parse(periods.week)) return 'PAST_WEEK'
  if (time >= Date.parse(periods.month)) return 'PAST_MONTH'
  return 'EARLIER'
}
