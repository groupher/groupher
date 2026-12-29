import * as Icon from '@groupher/icons/site'
import { useCallback, useEffect, useRef, useState } from 'react'

import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'
import Drawer from '~/ui/Drawer'

import { permissionLabel } from '../../Admin/permissionLabel'
import AgentLogo from './AgentLogo'
import CredentialError from './CredentialError'
import GrantAdder from './GrantAdder'
import GrantCommunity from './GrantCommunity'
import GrantEditor from './GrantEditor'
import useSalon from './salon/mcp'
import { type Credential, type credentialState, permissionKeys } from './spec'

type Props = {
  credential: Credential
  suspended: boolean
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
  suspended,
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
  const previousFocus = useRef<HTMLElement | null>(null)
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
  const attachPanel = useCallback((node: HTMLDivElement | null) => {
    panel.current = node
    if (!node) return
    const focused = document.activeElement
    if (focused instanceof HTMLElement && !node.contains(focused)) previousFocus.current = focused
    node.focus()
    return () => {
      panel.current = null
      // The Drawer releases background inertness during the same unmount.
      queueMicrotask(() => {
        if (!panel.current && document.activeElement === document.body)
          previousFocus.current?.focus()
      })
    }
  }, [])
  useEffect(() => {
    if (suspended) return

    const frame = requestAnimationFrame(() => {
      const dialog = panel.current
      if (dialog && !dialog.contains(document.activeElement)) dialog.focus()
    })
    return () => cancelAnimationFrame(frame)
  }, [suspended])
  useEffect(() => {
    if (suspended) return

    const handleDialogKeys = (event: KeyboardEvent) => {
      if (event.defaultPrevented || !panel.current) return
      if (event.key === 'Escape') onClose()
      if (event.key !== 'Tab') return

      const dialog = panel.current
      const controls = Array.from(
        dialog.querySelectorAll<HTMLElement>(
          'button, a[href], input, select, textarea, summary, [tabindex]',
        ),
      ).filter(
        (element) =>
          element.tabIndex >= 0 && !element.matches(':disabled') && element.getClientRects().length,
      )
      const first = controls[0]
      const last = controls.at(-1)
      const focused = document.activeElement
      if (
        !first ||
        !dialog.contains(focused) ||
        focused === dialog ||
        focused === (event.shiftKey ? first : last)
      ) {
        event.preventDefault()
        const next = (event.shiftKey ? last : first) ?? dialog
        next.focus()
      }
    }
    document.addEventListener('keydown', handleDialogKeys)
    return () => document.removeEventListener('keydown', handleDialogKeys)
  }, [onClose, suspended])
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
    <Drawer show modal suspended={suspended} wide={false} onClose={onClose}>
      <div
        ref={attachPanel}
        aria-modal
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
            <Icon.Close className={s.closeIcon} />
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
                        {permissionLabel(t, key)}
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
              onClick={() => void change(() => onRotate(id), false)}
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
