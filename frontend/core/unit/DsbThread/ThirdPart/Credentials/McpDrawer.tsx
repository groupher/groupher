import CloseLight from '@groupher/icons/site/Close'
import { useEffect, useRef, useState } from 'react'

import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'
import Drawer from '~/ui/Drawer'

import AgentLogo from './AgentLogo'
import CredentialError from './CredentialError'
import GrantAdder from './GrantAdder'
import GrantCommunity from './GrantCommunity'
import GrantEditor from './GrantEditor'
import useSalon from './salon/mcp'
import { type Credential, type credentialState, permissionKeys } from './spec'

type Props = {
  credential: Credential
  state: ReturnType<typeof credentialState>
  accountScope: string
  onClose: () => void
  refresh: () => void
  pending: boolean
  onRevoke: (id: string) => Promise<unknown>
  onRotate: (id: string) => Promise<unknown>
  onRemove: (input: { id: string; community: string }) => Promise<unknown>
}

export default function McpDrawer({
  credential,
  state,
  accountScope,
  onClose,
  refresh,
  pending,
  onRevoke,
  onRotate,
  onRemove,
}: Props) {
  const { t } = useTrans()
  const s = useSalon()
  const [failed, setFailed] = useState(false)
  const panel = useRef<HTMLDivElement>(null)
  const { id, grants, name, type, issuer, issuedAt, expiresAt, lastUsedAt, prefix } = credential
  const active = state === 'active'
  const oauth = type === 'OAUTH'
  const label = oauth ? `${name} #${id}` : name
  const grantProps = {
    mode: 'MCP',
    accountScope,
    credentialId: id,
    tPrefix: 'dsb.mcp',
    onSaved: refresh,
  } as const
  useEffect(() => {
    const previous = document.activeElement
    panel.current?.focus()
    return () => {
      if (previous instanceof HTMLElement) previous.focus()
    }
  }, [])
  useEffect(() => {
    const closeOnEscape = (event: KeyboardEvent) => {
      if (event.key === 'Escape' && !event.defaultPrevented) onClose()
    }
    document.addEventListener('keydown', closeOnEscape)
    return () => document.removeEventListener('keydown', closeOnEscape)
  }, [onClose])
  const change = async (request: () => Promise<unknown>, close = true) => {
    setFailed(false)
    try {
      await request()
      if (close) onClose()
    } catch {
      setFailed(true)
    }
  }
  return (
    <Drawer show wide={false} onClose={onClose}>
      <div
        ref={panel}
        tabIndex={-1}
        role='dialog'
        aria-label={t('dsb.mcp.details')}
        className={s.drawer}
      >
        <header className={s.header}>
          <div className={s.row}>
            <AgentLogo name={name} type={type} />
            <h2 className={s.title}>{name}</h2>
          </div>
          <button
            type='button'
            className={s.closeButton}
            aria-label={t('dsb.mcp.close')}
            onClick={onClose}
          >
            <CloseLight className={s.closeIcon} />
          </button>
        </header>
        <div className={s.group}>
          <h3 className={s.heading}>{t('dsb.mcp.details')}</h3>
          {active && credential.canUpdate && oauth && (
            <p className={s.muted}>{t('dsb.mcp.grant_notice')}</p>
          )}
          {credential.unmanagedGrantCount > 0 ? (
            <p className={s.muted}>{t('dsb.mcp.limited')}</p>
          ) : (
            !grants.length && <p className={s.muted}>{t('dsb.mcp.identity_scope')}</p>
          )}
          {grants.map((grant) => {
            const keys = permissionKeys(grant)
            return (
              <section className={s.grant} key={grant.id}>
                <GrantCommunity community={grant.community} />
                <div className={s.row}>
                  {keys.length ? (
                    keys.map((key) => (
                      <span key={key} title={key} className={s.badge}>
                        {key === 'analysis.web.read' ? t('dsb.mcp.read_analytics') : key}
                      </span>
                    ))
                  ) : (
                    <span className={s.muted}>{t('dsb.mcp.identity_scope')}</span>
                  )}
                </div>
                {active && grant.canUpdate && <GrantEditor {...grantProps} grant={grant} />}
                {active && grant.canRevoke && (
                  <Button
                    ghost
                    red
                    size='small'
                    ariaLabel={`${t('dsb.mcp.remove')} ${grant.community.slug}`}
                    disabled={pending}
                    onClick={() =>
                      void change(() => onRemove({ id, community: grant.community.slug }), false)
                    }
                  >
                    {t('dsb.mcp.remove')}
                  </Button>
                )}
              </section>
            )
          })}
          {active && credential.canUpdate && (
            <GrantAdder {...grantProps} existing={grants.map((grant) => grant.community.slug)} />
          )}
        </div>
        <dl className={s.metadata}>
          <div>
            <dt>{t('dsb.mcp.method')}</dt>
            <dd className={s.value}>
              {oauth ? 'OAuth' : t('dsb.mcp.manual')}{' '}
              <span className={active ? s.active : s.badge}>{t(`dsb.mcp.${state}`)}</span>
            </dd>
          </div>
          <div>
            <dt>{t('dsb.mcp.issuer')}</dt>
            <dd className={s.value}>{issuer.login}</dd>
          </div>
          {oauth && (
            <div>
              <dt>{t('dsb.mcp.authorization_id')}</dt>
              <dd className={s.value}>#{id}</dd>
            </div>
          )}
          {prefix && (
            <div>
              <dt>{t('dsb.mcp.token_prefix')}</dt>
              <dd className={s.value}>{prefix}…</dd>
            </div>
          )}
          <div>
            <dt>{t('dsb.mcp.issued')}</dt>
            <dd className={s.value}>{new Date(issuedAt).toLocaleString()}</dd>
          </div>
          <div>
            <dt>{t('dsb.mcp.expires')}</dt>
            <dd className={s.value}>{new Date(expiresAt).toLocaleString()}</dd>
          </div>
          {oauth && (
            <div>
              <dt>{t('dsb.mcp.last_used')}</dt>
              <dd className={s.value}>
                {lastUsedAt ? new Date(lastUsedAt).toLocaleString() : t('dsb.mcp.unused')}
              </dd>
            </div>
          )}
        </dl>
        {failed && <CredentialError />}
        <div className={s.controls}>
          {active && !oauth && credential.canRotate && (
            <Button
              ghost
              ariaLabel={`${t('dsb.mcp.rotate')} ${name}`}
              disabled={pending}
              onClick={() => void change(() => onRotate(id))}
            >
              {t('dsb.mcp.rotate')}
            </Button>
          )}
          {credential.canRevokeCredential &&
            (active || (state === 'expired' && credential.isOwner)) && (
              <Button
                red
                ghost
                ariaLabel={`${t('dsb.mcp.revoke')} ${label}`}
                disabled={pending}
                onClick={() => void change(() => onRevoke(id))}
              >
                {t('dsb.mcp.revoke')}
              </Button>
            )}
        </div>
      </div>
    </Drawer>
  )
}
