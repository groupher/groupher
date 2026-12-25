import type { ApiAccessStage, ApiExecutionStatus } from '~/graphql/generated/enums'
import type { TTransKey } from '~/spec'

/** 传输成功和执行结果独立解释；未知保持未知。 */
export const apiExecutionLabels = {
  SUCCEEDED: 'monitor.succeeded',
  PARTIAL_FAILED: 'monitor.partialFailed',
  FAILED: 'monitor.failed',
  NOT_EXECUTED: 'monitor.notExecuted',
  UNKNOWN: 'monitor.unknown',
} as const satisfies Record<ApiExecutionStatus, TTransKey>

/** 准入决定的四个采集阶段，不与执行错误分类混用。 */
export const apiStageLabels = {
  ORIGIN_VALIDATION: 'monitor.stageOrigin',
  CREDENTIAL_AUTHENTICATION: 'monitor.stageCredential',
  OPERATION_ADMISSION: 'monitor.stageOperation',
  FIELD_AUTHORIZATION: 'monitor.stageField',
} as const satisfies Record<ApiAccessStage, TTransKey>
