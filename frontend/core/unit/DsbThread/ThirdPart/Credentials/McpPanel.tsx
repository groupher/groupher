import { type ReactNode, useState } from 'react'

import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'
import Modal from '~/ui/Modal'

import CredentialSecret from './CredentialSecret'
import McpCredentialCard from './McpCredentialCard'
import McpDrawer from './McpDrawer'
import McpGuide from './McpGuide'
import useSalon from './salon/mcp'
import { type Credential, credentialState } from './spec'

type Props = {
  entries: Credential[]
  observedAt: number
  accountScope: string
  form: ReactNode
  secret: { token: string; rotatedCredentialId?: string } | null
  clearSecret: () => void
  refresh: () => void
  onRevoke: (id: string) => Promise<unknown>
  onRotate: (id: string) => Promise<unknown>
  onRemove: (input: { id: string; community: string }) => Promise<unknown>
  pending: boolean
  paginated: boolean
  loaded: boolean
}

export default function McpPanel({
  entries,
  observedAt,
  accountScope,
  form,
  secret,
  clearSecret,
  refresh,
  onRevoke,
  onRotate,
  onRemove,
  pending,
  paginated,
  loaded,
}: Props) {
  const { t } = useTrans()
  const s = useSalon()
  const [creating, setCreating] = useState(false)
  const [selected, setSelected] = useState<string | null>(null)
  const current = entries.find((item) => item.id === selected)
  const modalOpen = creating || Boolean(secret)
  const apps: ReactNode[] = []
  const manual: ReactNode[] = []
  const history: ReactNode[] = []
  for (const credential of entries) {
    const state = credentialState(credential, observedAt)
    const group = state !== 'active' ? history : credential.type === 'OAUTH' ? apps : manual
    group.push(
      <McpCredentialCard
        key={credential.id}
        credential={credential}
        state={state}
        onDetails={() => setSelected(credential.id)}
      />,
    )
  }
  return (
    <div className='space-y-8'>
      <McpGuide />
      {paginated && <p className={s.muted}>{t('dsb.mcp.page_hint')}</p>}
      <section className={s.group}>
        <h3 className={s.heading}>
          {t('dsb.mcp.apps')} ({apps.length})
        </h3>
        {apps}
        {loaded && !apps.length && <p className={s.muted}>{t('dsb.mcp.empty')}</p>}
      </section>
      {history.length > 0 && (
        <details className={s.separator}>
          <summary className={s.summary}>
            {t('dsb.mcp.history')} ({history.length})
          </summary>
          <div className='mt-4 space-y-3'>{history}</div>
        </details>
      )}
      <details className={s.separator}>
        <summary className={s.summary}>{t('dsb.mcp.advanced')}</summary>
        <section className='mt-4 space-y-3'>
          <div className={s.header}>
            <h3 className={s.heading}>
              {t('dsb.mcp.manuals')} ({manual.length})
            </h3>
            <Button ghost size='small' onClick={() => setCreating(true)}>
              {t('dsb.mcp.create_button')}
            </Button>
          </div>
          {manual}
          {loaded && !manual.length && <p className={s.muted}>{t('dsb.mcp.no_manual')}</p>}
        </section>
      </details>
      {current && (
        <McpDrawer
          key={current.id}
          credential={current}
          suspended={modalOpen}
          state={credentialState(current, observedAt)}
          accountScope={accountScope}
          onClose={() => setSelected(null)}
          refresh={refresh}
          pending={pending}
          onRevoke={onRevoke}
          onRotate={onRotate}
          onRemove={onRemove}
        />
      )}
      {modalOpen && (
        <Modal
          show
          showCloseBtn
          width='480px'
          onClose={() => {
            setCreating(false)
            if (secret?.rotatedCredentialId === selected) setSelected(null)
            clearSecret()
          }}
        >
          <div className={s.modal}>
            <h3 className={s.title}>
              {t(secret ? 'dsb.mcp.token_ready' : 'dsb.mcp.create_manual')}
            </h3>
            {secret ? (
              <CredentialSecret secret={secret.token} tPrefix='dsb.mcp' />
            ) : (
              <>
                <p className={s.muted}>{t('dsb.mcp.manual_hint')}</p>
                {form}
              </>
            )}
          </div>
        </Modal>
      )}
    </div>
  )
}
