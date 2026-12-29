import { useMutation, useQuery } from '@tanstack/react-query'
import { useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import { Q } from '~/query'
import { addCredentialGrant } from '~/schemas/pages/credentials'
import Button from '~/ui/Buttons/Button'
import PermissionChecklist from '~/unit/DsbThread/Admin/PermissionChecklist'

import CredentialError from './CredentialError'

export default function GrantAdder({
  mode,
  credentialId,
  existing,
  accountScope,
  tPrefix,
  onSaved,
}: {
  mode: 'API' | 'MCP'
  credentialId: string
  existing: string[]
  accountScope: string
  tPrefix: 'dsb.api_tokens' | 'dsb.mcp'
  onSaved: () => void
}) {
  const { t } = useTrans()
  const [community, setCommunity] = useState('')
  const [permissions, setPermissions] = useState<string[]>([])
  const communities = useQuery(Q.credential.communities(accountScope))
  const options = useQuery({
    ...Q.credential.grantOptions(mode, community, accountScope),
    enabled: Boolean(community),
  })
  const add = useMutation({
    mutationFn: () =>
      browserGraphQLRequest(
        addCredentialGrant,
        {
          id: credentialId,
          community,
          permissions: JSON.stringify(Object.fromEntries(permissions.map((key) => [key, true]))),
        },
        { accountScope },
      ),
    onSuccess: () => {
      setCommunity('')
      setPermissions([])
      onSaved()
    },
  })
  const available = communities.data?.filter((item) => !existing.includes(item.slug)) || []

  if (communities.isError)
    return (
      <CredentialError retry={() => void communities.refetch()} pending={communities.isFetching} />
    )
  if (available.length === 0) return null

  return (
    <span className='flex flex-col gap-2'>
      <select
        value={community}
        onChange={(event) => {
          setCommunity(event.target.value)
          setPermissions([])
          add.reset()
        }}
      >
        <option value=''>{t(`${tPrefix}.add_grant`)}</option>
        {available.map((item) => (
          <option key={item.slug} value={item.slug}>
            {item.title || item.slug}
          </option>
        ))}
      </select>
      {options.isError && (
        <CredentialError retry={() => void options.refetch()} pending={options.isFetching} />
      )}
      {community && options.data && (
        <>
          <PermissionChecklist
            labels={
              mode === 'MCP' ? { 'analysis.web.read': t('dsb.mcp.read_analytics') } : undefined
            }
            grantablePermissions={options.data.map((option) => option.action)}
            permissions={permissions}
            requirements={Object.fromEntries(
              (options.data || []).map((option) => [option.action, option.requires]),
            )}
            onChange={(key, checked) =>
              setPermissions((current) =>
                checked ? [...current, key] : current.filter((item) => item !== key),
              )
            }
          />
          {add.error && <CredentialError />}
          <Button
            ghost
            size='small'
            type='button'
            disabled={add.isPending || (mode === 'API' && permissions.length === 0)}
            onClick={() => add.mutate()}
          >
            {t(`${tPrefix}.add`)}
          </Button>
        </>
      )}
    </span>
  )
}
