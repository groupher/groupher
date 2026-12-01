import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useClipboard from '~/hooks/useClipboard'
import useInterval from '~/hooks/useInterval'
import useTrans from '~/hooks/useTrans'
import { Q } from '~/query'
import { apiTokenMutationKeys } from '~/query/apiToken'
import { invalidatePrefix } from '~/query/invalidation'
import { createApiToken, revokeApiToken } from '~/schemas/pages/apiToken'
import PermissionChecklist from '~/unit/DsbThread/Admin/PermissionChecklist'

export default function ApiTokens({
  community,
  accountScope,
}: {
  community: string
  accountScope: string
}) {
  const { t } = useTrans()
  const client = useQueryClient()
  const [page, setPage] = useState(1)
  const [permissions, setPermissions] = useState<string[]>([])
  const [clipboard, copy] = useClipboard()
  const [now, setNow] = useState(Date.now)
  const [secret, setSecret] = useState('')
  const options = useQuery(Q.apiToken.grantOptions(community, accountScope))
  const list = useQuery(Q.apiToken.list(community, accountScope, page))
  useInterval(
    () => setNow(Date.now()),
    list.data?.entries.some((token) => !token.revokedAt && Date.parse(token.expiresAt) > now)
      ? 1000
      : null,
  )
  const refresh = () => invalidatePrefix(client, ['apiToken', community, accountScope, 'list'])
  const create = useMutation({
    mutationKey: apiTokenMutationKeys.create(community, accountScope),
    mutationFn: async (form: FormData) => {
      const { createApiToken: result } = await browserGraphQLRequest(
        createApiToken,
        {
          community,
          name: String(form.get('name')),
          expiresAt: new Date(String(form.get('expiry'))).toISOString(),
          permissions: JSON.stringify(Object.fromEntries(permissions.map((key) => [key, true]))),
        },
        { accountScope },
      )
      setPage(1)
      setSecret(result.token)
    },
    onSuccess: refresh,
  })
  const revoke = useMutation({
    mutationKey: apiTokenMutationKeys.revoke(community, accountScope),
    mutationFn: (id: string) =>
      browserGraphQLRequest(revokeApiToken, { community, id }, { accountScope }),
    onSuccess: () => {
      setSecret('')
      return refresh()
    },
  })
  const error = clipboard.error || options.error || list.error || create.error || revoke.error
  return (
    <section className='flex flex-col gap-4'>
      {error && <p role='alert'>{error.message}</p>}
      {options.data && (
        <form
          className='flex flex-col gap-3'
          onSubmit={(event) => {
            event.preventDefault()
            create.mutate(new FormData(event.currentTarget))
          }}
        >
          <label>
            {t('dsb.api_tokens.name')} <input required maxLength={100} name='name' />
          </label>
          <label>
            {t('dsb.api_tokens.expires')} <input required name='expiry' type='datetime-local' />
          </label>
          <PermissionChecklist
            grantablePermissions={options.data}
            permissions={permissions}
            onChange={(key, checked) =>
              setPermissions((current) =>
                checked ? [...current, key] : current.filter((item) => item !== key),
              )
            }
          />
          <button type='submit' disabled={!permissions.length || create.isPending}>
            {t('dsb.api_tokens.create')}
          </button>
        </form>
      )}
      {secret && (
        <label>
          {t('dsb.api_tokens.copy_once')}{' '}
          <input readOnly value={secret} onFocus={(event) => event.target.select()} />
        </label>
      )}
      {secret && (
        <button type='button' onClick={() => void copy(secret)}>
          {t(clipboard.value === secret ? 'dsb.api_tokens.copied' : 'dsb.api_tokens.copy')}
        </button>
      )}
      {list.isPending && <p role='status'>{t('dsb.api_tokens.loading')}</p>}
      {list.data?.entries.length === 0 && <p>{t('dsb.api_tokens.empty')}</p>}
      {list.data?.entries.map((token) => (
        <article className='flex flex-col gap-1' key={token.id}>
          <strong>{token.name}</strong>
          <span>
            {token.prefix}… · {t('dsb.api_tokens.issuer')} {token.userId}
          </span>
          <span>{Object.keys(token.permissions || {}).join(', ')}</span>
          <span>
            {t('dsb.api_tokens.expires')} {new Date(token.expiresAt).toLocaleString()}
          </span>
          {token.revokedAt ? (
            <span>{t('dsb.api_tokens.revoked')}</span>
          ) : Date.parse(token.expiresAt) <= now ? (
            <span>{t('dsb.api_tokens.expired')}</span>
          ) : (
            <>
              <span>{t('dsb.api_tokens.active')}</span>
              <button
                type='button'
                disabled={revoke.isPending}
                onClick={() => revoke.mutate(token.id)}
              >
                {t('dsb.api_tokens.revoke')}
              </button>
            </>
          )}
        </article>
      ))}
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
