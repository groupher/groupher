/** 校验已提交的日志 UUID；空值表示不按此字段筛选。 */
export const isCompleteLogId = (value: string) =>
  !value || /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(value)

/** 将排他时间上界显示为实际包含的最后一个 UTC 日期。 */
export const inclusiveEndDate = (before: string) =>
  new Date(Date.parse(before) - 1).toISOString().slice(0, 10)

/** 将包含整日的结束日期转换为次日 UTC 零点。 */
export const exclusiveEndDate = (day: string) =>
  new Date(Date.parse(`${day}T00:00:00.000Z`) + 86_400_000).toISOString()
