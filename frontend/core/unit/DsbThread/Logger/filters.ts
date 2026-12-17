import { validDay } from '~/unit/ObserverGroups/periods'

import { LOG_SEARCH_KEYS, type TLogSearch } from './spec'

/** 与服务端 byte_size 合同一致，文本最多 512 个 UTF-8 字节。 */
export const isValidLogText = (value: string) => new TextEncoder().encode(value).byteLength <= 512

/** 校验已提交的日志 UUID；空值表示不按此字段筛选。 */
export const isCompleteLogId = (value: string) =>
  !value || /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(value)

/** 将排他时间上界显示为实际包含的最后一个 UTC 日期。 */
export const inclusiveEndDate = (before: string) =>
  new Date(Date.parse(before) - 1).toISOString().slice(0, 10)

/** 将包含整日的结束日期转换为次日 UTC 零点。 */
export const exclusiveEndDate = (day: string) =>
  new Date(Date.parse(`${day}T00:00:00.000Z`) + 86_400_000).toISOString()

/** Job ID 必须可无损表示为 GraphQL 正 Int，避免 NaN 被序列化为空值。 */
export const isValidLogJobId = (value: string) =>
  !value ||
  (/^[1-9]\d*$/.test(value) &&
    Number.isSafeInteger(Number(value)) &&
    Number(value) <= 2_147_483_647)

/** 只接受有效 UTC ISO 时间，拒绝无效日期被 Date 自动滚动。 */
export const isValidLogTime = (value: string) => {
  if (!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?Z$/.test(value)) return false
  const time = new Date(value)
  return Number.isFinite(time.getTime()) && time.toISOString().slice(0, 19) === value.slice(0, 19)
}

/** 规范化路由搜索参数；无效日期回到默认窗口，其他无效维度显式拒绝。 */
export const validateLogSearch = (input: Record<string, unknown>): TLogSearch => {
  const result: TLogSearch = {}
  for (const key of LOG_SEARCH_KEYS) {
    const raw = input[key]
    if (raw == null || raw === '') continue
    const value = key === 'jobId' && typeof raw === 'number' ? String(raw) : raw
    if (typeof value !== 'string' || !isValidLogText(value))
      throw new Error(`Invalid log filter: ${key}`)
    if (['after', 'before', 'selectedAfter', 'selectedBefore'].includes(key)) {
      if (isValidLogTime(value)) result[key] = value
      continue
    }
    if (key === 'jobId' && !isValidLogJobId(value)) throw new Error('Invalid log filter: jobId')
    if (key === 'component' && !['command', 'ticket_projection'].includes(value))
      throw new Error('Invalid log filter: component')
    if (key === 'level' && !['info', 'warning', 'error'].includes(value))
      throw new Error('Invalid log filter: level')
    if ((key === 'ticketId' || key === 'operationRef') && !isCompleteLogId(value))
      throw new Error(`Invalid log filter: ${key}`)
    result[key] = value
  }
  const eventDay = validDay(input.eventDay)
  if (eventDay) result.eventDay = eventDay
  if (typeof input.eventId === 'string' && isCompleteLogId(input.eventId))
    result.eventId = input.eventId
  return result
}
