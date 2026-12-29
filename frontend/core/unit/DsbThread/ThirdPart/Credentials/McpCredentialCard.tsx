import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'

import AgentLogo from './AgentLogo'
import GrantCommunity from './GrantCommunity'
import useSalon from './salon/mcp'
import { type Credential, type credentialState, permissionKeys } from './spec'

type Props = {
  credential: Credential
  state: ReturnType<typeof credentialState>
  onDetails: () => void
}

export default function McpCredentialCard({ credential, state, onDetails }: Props) {
  const { t } = useTrans()
  const s = useSalon()
  const { grants, name, type } = credential
  const count = grants.reduce((sum, grant) => sum + permissionKeys(grant).length, 0)
  return (
    <article className={s.card}>
      <AgentLogo name={name} type={type} />
      <div className={s.body}>
        <div className={s.top}>
          <div className={s.row}>
            <h4 className={s.name}>{name}</h4>
            <span className={state === 'active' ? s.active : s.badge}>{t(`dsb.mcp.${state}`)}</span>
          </div>
          {grants.length > 0 && (
            <div className={s.communities}>
              {grants.slice(0, 3).map(({ id, community }) => (
                <GrantCommunity key={id} community={community} />
              ))}
              {grants.length > 3 && <span className={s.badge}>+{grants.length - 3}</span>}
            </div>
          )}
        </div>
        <div className={s.header}>
          <div className={s.muted}>
            {count} {t(count === 1 ? 'dsb.mcp.permission' : 'dsb.mcp.permissions')}
            {credential.unmanagedGrantCount > 0 ? (
              <> · {t('dsb.mcp.limited')}</>
            ) : (
              count === 0 && <> · {t('dsb.mcp.identity_scope')}</>
            )}
          </div>
          <Button
            ghost
            size='small'
            ariaLabel={`${t('dsb.mcp.details')} ${name} #${credential.id}`}
            onClick={onDetails}
          >
            {t('dsb.mcp.view')}
          </Button>
        </div>
      </div>
    </article>
  )
}
