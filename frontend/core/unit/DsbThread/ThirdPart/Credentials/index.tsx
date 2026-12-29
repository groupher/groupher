import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import { Q } from '~/query'
import { credentialListPrefix, credentialMutationKeys } from '~/query/credentials'
import { invalidatePrefix } from '~/query/invalidation'
import {
  revokeCredential,
  revokeCredentialGrant,
  rotateCredential,
} from '~/schemas/pages/credentials'
import Button from '~/ui/Buttons/Button'

import { permissionLabel } from '../../Admin/permissionLabel'
import CredentialError from './CredentialError'
import CredentialForm from './CredentialForm'
import CredentialSecret from './CredentialSecret'
import GrantAdder from './GrantAdder'
import GrantEditor from './GrantEditor'
import McpPanel from './McpPanel'
import useCredentialExpiry from './useCredentialExpiry'

type CredentialMode = 'API' | 'MCP'

export default function Credentials({
  mode,
  community,
  accountScope,
  tPrefix,
  allowEmptyPermissions,
}: {
  mode: CredentialMode
  community: string
  accountScope: string
  tPrefix: 'dsb.api_tokens' | 'dsb.mcp'
  allowEmptyPermissions: boolean
}) {
  const { t } = useTrans()
  const client = useQueryClient()
  const [page, setPage] = useState(1)
  const [secret, setSecret] = useState<{ token: string; rotatedCredentialId?: string } | null>(null)
  const mcp = mode === 'MCP'
  const list = useQuery(Q.credential.list(mode, accountScope, page))
  const refresh = () => invalidatePrefix(client, credentialListPrefix(mode, accountScope))
  const observedAt = useCredentialExpiry(list.data?.entries, list.refetch, mode, accountScope, page)
  const revoke = useMutation({
    mutationKey: credentialMutationKeys.revoke(mode, community, accountScope),
    mutationFn: (id: string) => browserGraphQLRequest(revokeCredential, { id }, { accountScope }),
    onSuccess: () => {
      setSecret(null)
      return refresh()
    },
  })
  const rotate = useMutation({
    mutationKey: credentialMutationKeys.rotate(mode, community, accountScope),
    mutationFn: async (id: string) => {
      const { rotateCredential: result } = await browserGraphQLRequest(
        rotateCredential,
        { id },
        { accountScope },
      )
      setSecret({ token: result.token, rotatedCredentialId: id })
    },
    onSuccess: refresh,
  })
  const revokeGrant = useMutation({
    mutationKey: credentialMutationKeys.revokeGrant(mode, community, accountScope),
    mutationFn: (input: { id: string; community: string }) =>
      browserGraphQLRequest(revokeCredentialGrant, input, { accountScope }),
    onSuccess: refresh,
  })
  const mutationError = revoke.error || rotate.error || revokeGrant.error
  const form = (
    <CredentialForm
      key={JSON.stringify([mode, community, accountScope])}
      mode={mode}
      community={community}
      tPrefix={tPrefix}
      accountScope={accountScope}
      allowEmptyPermissions={allowEmptyPermissions}
      onCreated={(token) => {
        setPage(1)
        setSecret({ token })
        return refresh()
      }}
    />
  )

  return (
    <section className='flex flex-col gap-4'>
      {mcp ? (
        <McpPanel
          entries={list.data?.entries ?? []}
          observedAt={observedAt}
          form={form}
          accountScope={accountScope}
          secret={secret}
          clearSecret={() => setSecret(null)}
          refresh={refresh}
          onRevoke={revoke.mutateAsync}
          onRotate={rotate.mutateAsync}
          onRemove={revokeGrant.mutateAsync}
          pending={revoke.isPending || rotate.isPending || revokeGrant.isPending}
          paginated={(list.data?.totalCount ?? 0) > 20}
          loaded={list.isSuccess}
        />
      ) : (
        form
      )}
      {list.isError && (
        <CredentialError retry={() => void list.refetch()} pending={list.isFetching} />
      )}
      {mutationError && <CredentialError />}
      {!mcp && secret && <CredentialSecret secret={secret.token} tPrefix={tPrefix} />}
      {list.isPending && <p role='status'>{t(`${tPrefix}.loading`)}</p>}
      {!mcp && !list.isError && list.data?.entries.length === 0 && <p>{t(`${tPrefix}.empty`)}</p>}
      {!mcp &&
        list.data?.entries.map((credential) => {
          const revoked = credential.status === 'REVOKED' || Boolean(credential.revokedAt)
          const expired =
            credential.status === 'EXPIRED' || Date.parse(credential.expiresAt) <= observedAt
          const active = !revoked && !expired
          const grants = credential.grants
            .map((grant) =>
              Object.keys(grant.permissions || {})
                .map((key) => permissionLabel(t, key))
                .join(', '),
            )
            .filter(Boolean)
          const label =
            credential.type === 'OAUTH' ? `${credential.name} #${credential.id}` : credential.name
          const grantDetails = (
            <div className='contents'>
              <span>{grants.join(' · ') || t(`${tPrefix}.no_permissions`)}</span>
              {credential.grants.map((grant) => (
                <span key={grant.id} className='flex flex-wrap items-center gap-2'>
                  {grant.community.slug}
                  {active && grant.canRevoke && (
                    <Button
                      ghost
                      size='small'
                      type='button'
                      ariaLabel={`${t(`${tPrefix}.revoke`)} ${label} ${grant.community.slug}`}
                      disabled={revokeGrant.isPending}
                      onClick={() =>
                        revokeGrant.mutate({
                          id: credential.id,
                          community: grant.community.slug,
                        })
                      }
                    >
                      {t(`${tPrefix}.revoke`)}
                    </Button>
                  )}
                  {active && grant.canUpdate && (
                    <GrantEditor
                      accountScope={accountScope}
                      credentialId={credential.id}
                      grant={grant}
                      onSaved={refresh}
                      tPrefix={tPrefix}
                      mode={mode}
                    />
                  )}
                </span>
              ))}
              {active && credential.canUpdate && (
                <GrantAdder
                  accountScope={accountScope}
                  credentialId={credential.id}
                  existing={credential.grants.map((grant) => grant.community.slug)}
                  onSaved={refresh}
                  tPrefix={tPrefix}
                  mode={mode}
                />
              )}
            </div>
          )
          return (
            <article className='flex flex-col gap-1' key={credential.id}>
              <strong>{credential.name}</strong>
              <span>
                {credential.type === 'OAUTH' ? 'OAuth' : t('dsb.mcp.manual')} ·{' '}
                {credential.prefix && `${credential.prefix}… · `} {t(`${tPrefix}.issuer`)}{' '}
                {credential.issuer.login}
              </span>
              {credential.type === 'OAUTH' && (
                <>
                  <span>
                    {t('dsb.mcp.authorization_id')} #{credential.id} · {t('dsb.mcp.issued')}{' '}
                    {new Date(credential.issuedAt).toLocaleString()}
                  </span>
                  <span>
                    {credential.lastUsedAt
                      ? `${t('dsb.mcp.last_used')} ${new Date(credential.lastUsedAt).toLocaleString()}`
                      : t('dsb.mcp.unused')}
                  </span>
                  {active && credential.canUpdate && <p>{t('dsb.mcp.grant_notice')}</p>}
                </>
              )}
              {grantDetails}
              <span>
                {t(`${tPrefix}.expires`)} {new Date(credential.expiresAt).toLocaleString()}
              </span>
              {revoked ? (
                <span>{t(`${tPrefix}.revoked`)}</span>
              ) : expired ? (
                <>
                  <span>{t(`${tPrefix}.expired`)}</span>
                  {credential.canRevokeCredential && credential.isOwner && (
                    <Button
                      ghost
                      size='small'
                      type='button'
                      ariaLabel={`${t(`${tPrefix}.revoke`)} ${label}`}
                      disabled={revoke.isPending}
                      onClick={() => revoke.mutate(credential.id)}
                    >
                      {t(`${tPrefix}.revoke`)}
                    </Button>
                  )}
                </>
              ) : (
                <>
                  <span>
                    {t(
                      credential.type === 'OAUTH'
                        ? 'dsb.mcp.authorization_active'
                        : `${tPrefix}.active`,
                    )}
                  </span>
                  <Button
                    ghost
                    size='small'
                    type='button'
                    ariaLabel={`${t(`${tPrefix}.revoke`)} ${label}`}
                    disabled={revoke.isPending || !credential.canRevokeCredential}
                    onClick={() => revoke.mutate(credential.id)}
                  >
                    {t(`${tPrefix}.revoke`)}
                  </Button>
                  {credential.type === 'MANUAL' && (
                    <Button
                      ghost
                      size='small'
                      type='button'
                      ariaLabel={`${t(`${tPrefix}.rotate`)} ${credential.name}`}
                      disabled={rotate.isPending || !credential.canRotate}
                      onClick={() => rotate.mutate(credential.id)}
                    >
                      {t(`${tPrefix}.rotate`)}
                    </Button>
                  )}
                </>
              )}
            </article>
          )
        })}
      {list.data && list.data.totalCount > 20 && (
        <nav>
          <Button
            ghost
            size='small'
            type='button'
            disabled={page === 1}
            onClick={() => setPage(page - 1)}
          >
            ←
          </Button>
          <span>{page}</span>
          <Button
            ghost
            size='small'
            type='button'
            disabled={page * 20 >= list.data.totalCount}
            onClick={() => setPage(page + 1)}
          >
            →
          </Button>
        </nav>
      )}
    </section>
  )
}
