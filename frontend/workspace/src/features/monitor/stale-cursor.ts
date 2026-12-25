import { GraphQLRequestError } from '~/graphql/client'

/** 仅识别服务端已失效的快照或游标；普通网络错误保留原查询位置重试。 */
export function staleMonitorCursor(error: unknown) {
  return (
    error instanceof GraphQLRequestError &&
    error.errors.some(({ extensions }) =>
      [
        'api_snapshot_changed',
        'invalid_api_cursor',
        'invalid_api_snapshot',
        'finding_snapshot_stale',
        'finding_query_snapshot_stale',
        'invalid_finding_cursor',
      ].includes(String(extensions?.code)),
    )
  )
}
