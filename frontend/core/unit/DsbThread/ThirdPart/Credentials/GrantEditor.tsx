import { useMutation, useQuery } from '@tanstack/react-query'
import { useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import { Q } from '~/query'
import { updateCredentialGrant } from '~/schemas/pages/credentials'
import Button from '~/ui/Buttons/Button'
import PermissionChecklist from '~/unit/DsbThread/Admin/PermissionChecklist'

import CredentialError from './CredentialError'

export default function GrantEditor({
  mode,
  credentialId,
  grant,
  accountScope,
  tPrefix,
  onSaved,
}: {
  mode: 'API' | 'MCP'
  credentialId: string
  grant: { id: string; community: { slug: string }; permissions: unknown }
  accountScope: string
  tPrefix: 'dsb.api_tokens' | 'dsb.mcp'
  onSaved: () => void
}) {
  const { t } = useTrans()
  const [open, setOpen] = useState(false)
  const [permissions, setPermissions] = useState<string[]>(
    Object.keys((grant.permissions || {}) as Record<string, boolean>),
  )
  const options = useQuery({
    ...Q.credential.grantOptions(mode, grant.community.slug, accountScope),
    enabled: open,
  })
  const update = useMutation({
    mutationFn: () =>
      browserGraphQLRequest(
        updateCredentialGrant,
        {
          id: credentialId,
          community: grant.community.slug,
          permissions: JSON.stringify(Object.fromEntries(permissions.map((key) => [key, true]))),
        },
        { accountScope },
      ),
    onSuccess: () => {
      setOpen(false)
      onSaved()
    },
  })

  if (!open) {
    return (
      <Button
        ghost
        size='small'
        type='button'
        onClick={() => {
          setPermissions(Object.keys(grant.permissions || {}))
          update.reset()
          setOpen(true)
        }}
      >
        {t(`${tPrefix}.edit_permissions`)}
      </Button>
    )
  }

  const grantable = options.data?.map((option) => option.action) || []
  const lockedPermissions = options.data
    ? permissions.filter((key) => !grantable.includes(key))
    : []

  return (
    <span className='flex flex-col gap-2'>
      {options.isError && (
        <CredentialError retry={() => void options.refetch()} pending={options.isFetching} />
      )}
      {options.data && (
        <PermissionChecklist
          labels={mode === 'MCP' ? { 'analysis.web.read': t('dsb.mcp.read_analytics') } : undefined}
          grantablePermissions={grantable}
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
      )}
      {lockedPermissions.map((key) => (
        <label key={key}>
          <input checked disabled type='checkbox' /> {key} ({t(`${tPrefix}.locked_permission`)})
        </label>
      ))}
      {update.error && <CredentialError />}
      <span className='flex gap-2'>
        <Button
          ghost
          size='small'
          type='button'
          disabled={
            !options.data || update.isPending || (mode === 'API' && permissions.length === 0)
          }
          onClick={() => update.mutate()}
        >
          {t(`${tPrefix}.save`)}
        </Button>
        <Button ghost size='small' type='button' onClick={() => setOpen(false)}>
          {t(`${tPrefix}.cancel`)}
        </Button>
      </span>
    </span>
  )
}
