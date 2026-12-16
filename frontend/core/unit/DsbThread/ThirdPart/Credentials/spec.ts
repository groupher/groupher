import type { PagedCredentialsQuery } from '~/lib/graphql/generated/graphql'

export type Credential = PagedCredentialsQuery['pagedCredentials']['entries'][number]
export type Grant = Credential['grants'][number]

/** 根据列表状态和观测时间确定凭据的展示状态。 */
export function credentialState(credential: Credential, now: number) {
  if (credential.status === 'REVOKED' || credential.revokedAt) return 'revoked'
  if (credential.status === 'EXPIRED' || Date.parse(credential.expiresAt) <= now) return 'expired'
  return 'active'
}

/** 读取授权中实际启用的权限。 */
export function permissionKeys(grant: Grant) {
  return Object.entries(grant.permissions ?? {})
    .filter(([, allowed]) => allowed === true)
    .map(([key]) => key)
}
