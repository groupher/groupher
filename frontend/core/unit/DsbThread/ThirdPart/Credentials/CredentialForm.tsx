import { useMutation, useQuery } from '@tanstack/react-query'
import { useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import { Q } from '~/query'
import { credentialMutationKeys } from '~/query/credentials'
import { createCredential } from '~/schemas/pages/credentials'
import Button from '~/ui/Buttons/Button'
import PermissionChecklist from '~/unit/DsbThread/Admin/PermissionChecklist'

import CredentialError from './CredentialError'

export default function CredentialForm({
  mode,
  community,
  tPrefix,
  accountScope,
  allowEmptyPermissions,
  onCreated,
}: {
  mode: 'API' | 'MCP'
  community: string
  tPrefix: 'dsb.api_tokens' | 'dsb.mcp'
  accountScope: string
  allowEmptyPermissions: boolean
  onCreated: (secret: string) => void
}) {
  const { t } = useTrans()
  const mcp = mode === 'MCP'
  const inputClass = mcp
    ? 'border-divider bg-transparent text-title block w-full rounded-lg border px-3 py-2'
    : undefined
  const [permissions, setPermissions] = useState<string[]>([])
  const [bindCommunity, setBindCommunity] = useState(true)
  const options = useQuery(Q.credential.grantOptions(mode, community, accountScope))
  const requirements = Object.fromEntries(
    (options.data || []).map((option) => [option.action, option.requires]),
  )
  const create = useMutation({
    mutationKey: credentialMutationKeys.create(mode, community, accountScope),
    mutationFn: async (form: FormData) => {
      const { createCredential: result } = await browserGraphQLRequest(
        createCredential,
        {
          mode,
          name: String(form.get('name')),
          expiresAt: new Date(String(form.get('expiry'))).toISOString(),
          grants: bindCommunity
            ? [
                {
                  community,
                  permissions: JSON.stringify(
                    Object.fromEntries(permissions.map((key) => [key, true])),
                  ),
                },
              ]
            : [],
        },
        { accountScope },
      )
      await onCreated(result.token)
    },
  })
  return (
    <>
      {options.isError && (
        <CredentialError retry={() => void options.refetch()} pending={options.isFetching} />
      )}
      {create.error && <CredentialError />}
      {options.data && (
        <form
          className='flex flex-col gap-3'
          onSubmit={(event) => {
            event.preventDefault()
            create.mutate(new FormData(event.currentTarget))
          }}
        >
          <label className={mcp ? 'text-digest space-y-1.5 text-sm' : undefined}>
            <span>{t(`${tPrefix}.name`)}</span>{' '}
            <input className={inputClass} required maxLength={80} name='name' />
          </label>
          <label className={mcp ? 'text-digest space-y-1.5 text-sm' : undefined}>
            <span>{t(`${tPrefix}.expires`)}</span>{' '}
            <input className={inputClass} required name='expiry' type='datetime-local' />
          </label>
          {allowEmptyPermissions && mode === 'MCP' && (
            <label className='text-digest flex items-center gap-2 text-sm'>
              <input
                checked={!bindCommunity}
                onChange={(event) => {
                  setPermissions([])
                  setBindCommunity(!event.target.checked)
                }}
                type='checkbox'
              />
              {t('dsb.mcp.no_community')}
            </label>
          )}
          {bindCommunity && (
            <PermissionChecklist
              labels={
                mode === 'MCP' ? { 'analysis.web.read': t('dsb.mcp.read_analytics') } : undefined
              }
              grantablePermissions={options.data.map((option) => option.action)}
              permissions={permissions}
              requirements={requirements}
              onChange={(key, checked) =>
                setPermissions((current) =>
                  checked ? [...current, key] : current.filter((item) => item !== key),
                )
              }
            />
          )}
          {mode === 'MCP' && <p className='text-digest text-sm'>{t('dsb.mcp.empty_capability')}</p>}
          <Button
            ghost
            size='small'
            type='submit'
            disabled={create.isPending || (mode === 'API' && permissions.length === 0)}
          >
            {t(`${tPrefix}.create`)}
          </Button>
        </form>
      )}
    </>
  )
}
