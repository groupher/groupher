/**
 * 处理已认证的工作流派发和状态查询。
 *
 * 尝试键 -> 实例标识 -> 分析或应用工作流
 */
import { jsonResponse } from '@groupher/service/http'

import {
  decodeDispatch,
  startWorkflow,
  FailedWorkflow,
  workflowInstanceId,
  workflowStatus,
  type Dispatch,
} from './core/workflowInstance'

type WorkflowBinding = Parameters<typeof startWorkflow>[0]

/** The authenticated Event Hub consumer is the only Docs dispatch entry. */
export const dispatchImport = async (
  request: Request,
  bindings: { ANALYSIS_WORKFLOW: WorkflowBinding; APPLY_WORKFLOW: WorkflowBinding },
  operation: 'dispatch' | 'status' = 'dispatch',
): Promise<Response> => {
  const key: Dispatch | null = decodeDispatch(await request.json().catch(() => null))
  if (!key) return jsonResponse({ errorCode: 'import_input_invalid', retryable: false }, 400)
  const binding = key.phase === 'analyze' ? bindings.ANALYSIS_WORKFLOW : bindings.APPLY_WORKFLOW
  try {
    if (operation === 'status') {
      const instanceId = workflowInstanceId(key)
      const status = await workflowStatus(binding, instanceId)
      return jsonResponse({ instanceId, status }, 200)
    }
    const instanceId = await startWorkflow(binding, key)
    return jsonResponse({ instanceId }, 200)
  } catch (error) {
    if (error instanceof FailedWorkflow) {
      return jsonResponse(
        {
          instanceId: error.instanceId,
          status: error.status,
          errorCode: error.message,
          retryable: false,
        },
        409,
      )
    }
    return jsonResponse({ errorCode: 'import_dispatch_unavailable', retryable: true }, 503)
  }
}
