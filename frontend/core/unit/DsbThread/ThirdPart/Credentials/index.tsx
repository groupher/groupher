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
import Modal from '~/ui/Modal'

import CredentialError from './CredentialError'
import CredentialForm from './CredentialForm'
import CredentialSecret from './CredentialSecret'
import GrantAdder from './GrantAdder'
import GrantEditor from './GrantEditor'
import McpCredentialCard from './McpCredentialCard'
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
  const [secret, setSecret] = useState('')
  const [showCredential, setShowCredential] = useState(false)
  const mcp = mode === 'MCP'
  const list = useQuery(Q.credential.list(mode, accountScope, page))
  const refresh = () => invalidatePrefix(client, credentialListPrefix(mode, accountScope))
  const observedAt = useCredentialExpiry(list.data?.entries, list.refetch, mode, accountScope, page)
  const revoke = useMutation({
    mutationKey: credentialMutationKeys.revoke(mode, community, accountScope),
    mutationFn: (id: string) => browserGraphQLRequest(revokeCredential, { id }, { accountScope }),
    onSuccess: () => {
      setSecret('')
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
      setSecret(result.token)
      if (mcp) setShowCredential(true)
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
        setSecret(token)
        return refresh()
      }}
    />
  )

  return (
    <section className='flex flex-col gap-4'>
      {mcp ? (
        <header className='flex flex-wrap items-center justify-between gap-3'>
          <h2 className='text-title text-lg font-semibold'>{t('dsb.mcp.authorizations')}</h2>
          <button
            className='bg-hoverBg text-title hover:bg-divider rounded-lg px-4 py-2 text-sm font-medium'
            type='button'
            onClick={() => setShowCredential(true)}
          >
            {t('dsb.mcp.create_manual')}
          </button>
        </header>
      ) : (
        form
      )}
      {mcp && showCredential && (
        <Modal
          show
          showCloseBtn
          width='480px'
          onClose={() => {
            setShowCredential(false)
            setSecret('')
          }}
        >
          <div className='space-y-4 p-5'>
            <h3 className='text-title text-lg font-semibold'>
              {t(secret ? 'dsb.mcp.token_ready' : 'dsb.mcp.create_manual')}
            </h3>
            {secret ? (
              <CredentialSecret secret={secret} tPrefix={tPrefix} />
            ) : (
              <>
                <p className='text-digest text-sm'>{t('dsb.mcp.manual_hint')}</p>
                {form}
              </>
            )}
          </div>
        </Modal>
      )}
      {list.isError && (
        <CredentialError retry={() => void list.refetch()} pending={list.isFetching} />
      )}
      {mutationError && <CredentialError />}
      {!mcp && secret && <CredentialSecret secret={secret} tPrefix={tPrefix} />}
      {list.isPending && <p role='status'>{t(`${tPrefix}.loading`)}</p>}
      {!list.isError && list.data?.entries.length === 0 && <p>{t(`${tPrefix}.empty`)}</p>}
      {list.data?.entries.map((credential) => {
        const revoked = credential.status === 'REVOKED' || Boolean(credential.revokedAt)
        const expired =
          credential.status === 'EXPIRED' || Date.parse(credential.expiresAt) <= observedAt
        const active = !revoked && !expired
        const grants = credential.grants
          .map((grant) => Object.keys(grant.permissions || {}).join(', '))
          .filter(Boolean)
        const label =
          credential.type === 'OAUTH' ? `${credential.name} #${credential.id}` : credential.name
        const grantDetails = (
          <div
            className={
              mcp ? 'border-divider text-digest space-y-2 border-t pt-3 text-sm' : 'contents'
            }
          >
            {(!mcp || credential.grants.length === 0) && (
              <span>{grants.join(' · ') || t(`${tPrefix}.no_permissions`)}</span>
            )}
            {credential.grants.map((grant) => (
              <span key={grant.id} className='flex flex-wrap items-center gap-2'>
                {grant.community.slug}
                {mcp && (
                  <span className='bg-hoverBg rounded-md px-2 py-1 text-xs'>
                    {Object.keys(grant.permissions || {}).join(', ') || t('dsb.mcp.no_permissions')}
                  </span>
                )}
                {active && grant.canRevoke && (
                  <button
                    type='button'
                    aria-label={`${t(`${tPrefix}.revoke`)} ${label} ${grant.community.slug}`}
                    disabled={revokeGrant.isPending}
                    onClick={() =>
                      revokeGrant.mutate({
                        id: credential.id,
                        community: grant.community.slug,
                      })
                    }
                  >
                    {t(`${tPrefix}.revoke`)}
                  </button>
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
        if (mcp) {
          return (
            <McpCredentialCard
              key={credential.id}
              credential={credential}
              state={revoked ? 'revoked' : expired ? 'expired' : 'active'}
              actions={
                <>
                  {active && credential.type === 'MANUAL' && (
                    <button
                      type='button'
                      className='border-divider text-title hover:bg-hoverBg rounded-lg border px-3 py-1.5 text-sm'
                      aria-label={`${t('dsb.mcp.rotate')} ${credential.name}`}
                      disabled={rotate.isPending || !credential.canRotate}
                      onClick={() => rotate.mutate(credential.id)}
                    >
                      {t('dsb.mcp.rotate')}
                    </button>
                  )}
                  {(active ||
                    (!revoked &&
                      expired &&
                      credential.isOwner &&
                      credential.canRevokeCredential)) && (
                    <button
                      type='button'
                      className='border-divider text-title hover:bg-hoverBg rounded-lg border px-3 py-1.5 text-sm'
                      aria-label={`${t('dsb.mcp.revoke')} ${label}`}
                      disabled={revoke.isPending || !credential.canRevokeCredential}
                      onClick={() => revoke.mutate(credential.id)}
                    >
                      {t('dsb.mcp.revoke')}
                    </button>
                  )}
                </>
              }
            >
              {active && credential.canUpdate && credential.type === 'OAUTH' && (
                <p className='text-digest text-sm'>{t('dsb.mcp.grant_notice')}</p>
              )}
              {grantDetails}
            </McpCredentialCard>
          )
        }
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
                  <button
                    type='button'
                    aria-label={`${t(`${tPrefix}.revoke`)} ${label}`}
                    disabled={revoke.isPending}
                    onClick={() => revoke.mutate(credential.id)}
                  >
                    {t(`${tPrefix}.revoke`)}
                  </button>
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
                <button
                  type='button'
                  aria-label={`${t(`${tPrefix}.revoke`)} ${label}`}
                  disabled={revoke.isPending || !credential.canRevokeCredential}
                  onClick={() => revoke.mutate(credential.id)}
                >
                  {t(`${tPrefix}.revoke`)}
                </button>
                {credential.type === 'MANUAL' && (
                  <button
                    type='button'
                    aria-label={`${t(`${tPrefix}.rotate`)} ${credential.name}`}
                    disabled={rotate.isPending || !credential.canRotate}
                    onClick={() => rotate.mutate(credential.id)}
                  >
                    {t(`${tPrefix}.rotate`)}
                  </button>
                )}
              </>
            )}
          </article>
        )
      })}
      {list.data && list.data.totalCount > 20 && (
        <nav>
          <button type='button' disabled={page === 1} onClick={() => setPage(page - 1)}>
            ←
          </button>
          <span>{page}</span>
          <button
            type='button'
            disabled={page * 20 >= list.data.totalCount}
            onClick={() => setPage(page + 1)}
          >
            →
          </button>
        </nav>
      )}
    </section>
  )
}
