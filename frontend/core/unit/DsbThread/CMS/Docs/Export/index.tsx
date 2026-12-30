import { useQuery } from '@tanstack/react-query'

import type { DocsCollectionsQuery } from '~/graphql/generated/graphql'
import useTrans from '~/hooks/useTrans'
import { graphqlQueryOptions } from '~/query'
import { docsCollections } from '~/schemas/pages/doc'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import { useDsbShellSession } from '~/stores/dsbShell/hooks'
import Button from '~/ui/Buttons/Button'

import PreviewSummary from './PreviewSummary'
import useSalon from './salon'
import useExport from './useExport'

const errors = {
  export_forbidden: 'dsb.doc.export.forbidden',
  export_expired: 'dsb.doc.export.expired',
  export_stale: 'dsb.doc.export.stale',
} as const

export default function DocExport() {
  const { t } = useTrans()
  const s = useSalon()
  const { slug: community } = useCommunity()
  const { accountScope, isLogin } = useAccount()
  const { demoMode } = useDsbShellSession()
  const catalog = useQuery({
    ...graphqlQueryOptions<DocsCollectionsQuery>(docsCollections, { community }, { accountScope }),
    enabled: !!accountScope && isLogin && !demoMode,
    staleTime: 0,
  })
  const { selection, update, preview, accepted, setAccepted, error, busy, submit } =
    useExport(community)
  if (!isLogin || demoMode || !accountScope) return null

  const collections = catalog.data?.docsCollections?.collections ?? []
  const ids = selection.collectionIds
  const valid =
    ids.length > 0 &&
    ids.length <= 300 &&
    ids.every((id) => collections.some((item) => item.id === id))
  const failure = Object.hasOwn(errors, error)
    ? errors[error as keyof typeof errors]
    : 'dsb.doc.export.failed'

  return (
    <section className={s.wrapper}>
      <h2 className={s.title}>{t('dsb.doc.export.title')}</h2>
      <p className={s.description}>{t('dsb.doc.export.desc')}</p>
      {catalog.isPending ? (
        <p role='status'>{t('dsb.doc.export.loading')}</p>
      ) : catalog.isError ? (
        <p role='alert' className={s.error}>
          {t('dsb.doc.export.failed')}
        </p>
      ) : !collections.length ? (
        <p>{t('dsb.doc.export.empty')}</p>
      ) : (
        <>
          <fieldset className={s.section} disabled={busy}>
            <legend>{t('dsb.doc.export.collections')}</legend>
            <div className={s.row}>
              {collections.map((item) => (
                <label className={s.label} key={item.id}>
                  <input
                    type='checkbox'
                    checked={ids.includes(item.id)}
                    onChange={(event) =>
                      update({
                        collectionIds: event.currentTarget.checked
                          ? [...ids, item.id]
                          : ids.filter((id) => id !== item.id),
                      })
                    }
                  />
                  {item.title} ({item.slug})
                </label>
              ))}
            </div>
          </fieldset>
          <div className={s.row}>
            <label className={s.label}>
              {t('dsb.doc.export.scope')}
              <select
                value={selection.scope}
                disabled={busy}
                onChange={(event) =>
                  update({
                    scope: event.currentTarget.value === 'draft' ? 'draft' : 'public',
                  })
                }
              >
                <option value='public'>{t('dsb.doc.export.public')}</option>
                <option value='draft'>{t('dsb.doc.export.draft')}</option>
              </select>
            </label>
            <label className={s.label}>
              {t('dsb.doc.export.format')}
              <select
                value={selection.format}
                disabled={busy}
                onChange={(event) =>
                  update({
                    format: event.currentTarget.value === 'markdown' ? 'markdown' : 'native',
                  })
                }
              >
                <option value='native'>{t('dsb.doc.export.native')}</option>
                <option value='markdown'>{t('dsb.doc.export.markdown')}</option>
              </select>
            </label>
          </div>
          <label className={s.label}>
            <input
              type='checkbox'
              disabled={busy}
              checked={selection.excludeExternal}
              onChange={(event) => update({ excludeExternal: event.currentTarget.checked })}
            />
            {t('dsb.doc.export.external')}
          </label>
          {!valid && <p className={s.description}>{t('dsb.doc.export.limit')}</p>}
          {error && (
            <p role='alert' className={s.error}>
              {t(failure)}
            </p>
          )}
          {preview && <PreviewSummary preview={preview} />}
          {preview?.token && preview.losses.length > 0 && (
            <label className={s.label}>
              <input
                type='checkbox'
                checked={accepted}
                disabled={busy}
                onChange={(event) => setAccepted(event.currentTarget.checked)}
              />
              {t('dsb.doc.export.confirm')}
            </label>
          )}
          <div className={s.row}>
            <Button disabled={busy || !valid} onClick={() => void submit(false)}>
              {t('dsb.doc.export.prepare')}
            </Button>
            {preview?.token && (
              <Button
                disabled={busy || !valid || (preview.losses.length > 0 && !accepted)}
                onClick={() => void submit(true)}
              >
                {t('dsb.doc.export.download')}
              </Button>
            )}
          </div>
        </>
      )}
    </section>
  )
}
