import type {
  VerificationIndex,
  VerificationDetail,
} from '../../local/dev-hub/src/shared/verification.ts'

export function readVerifications(
  root: string,
  options?: {
    id?: string
    attempt?: number
    now?: number
    current?: { workspaceId: string; candidateCommit: string; workspaceDigest: string } | null
  },
): Promise<VerificationIndex | VerificationDetail | null>
