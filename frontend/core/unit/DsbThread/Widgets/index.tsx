import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import {
  widgetInstallation,
  rotateWidgetInstallation,
  saveWidgetInstallation,
} from '~/schemas/pages/widgetInstallation'
import Button from '~/ui/Buttons/Button'

import AppearanceFields from './AppearanceFields'
import CodeArea from './CodeArea'
import RotateButton from './RotateButton'
import useSalon from './salon'

type Props = { community: string; accountScope: string; loaderUrl: string }

export default function WidgetInstallation({ community, accountScope, loaderUrl }: Props) {
  const { t } = useTrans()
  const s = useSalon()
  const cache = useQueryClient()
  const key = ['widgetInstallation', community, accountScope]
  const [notice, setNotice] = useState<'saved' | 'recopy' | null>(null)
  const settings = useQuery({
    queryKey: key,
    queryFn: async () =>
      (await browserGraphQLRequest(widgetInstallation, { community }, { accountScope }))
        .widgetInstallation ?? null,
  })
  const save = useMutation({
    mutationKey: [...key, 'save'],
    mutationFn: async (form: FormData) =>
      (
        await browserGraphQLRequest(
          saveWidgetInstallation,
          {
            community,
            captureEnvironment: form.has('captureEnvironment'),
            urlQueryAllowlist: String(form.get('queryKeys') ?? '')
              .split(/\s+/)
              .filter(Boolean),
            siteName: String(form.get('siteName') ?? ''),
            enabled: form.has('enabled'),
            theme: String(form.get('theme') ?? 'system'),
            wallpaper: String(form.get('wallpaper') ?? 'amber-mauve'),
            allowedOrigins: String(form.get('origins'))
              .split('\n')
              .map((line) => line.trim())
              .filter(Boolean),
          },
          { accountScope },
        )
      ).saveWidgetInstallation,
    onSuccess: (installation) => {
      cache.setQueryData(key, installation)
      setNotice('saved')
    },
  })
  const rotate = useMutation({
    mutationKey: [...key, 'rotate'],
    mutationFn: async (publicId: string) =>
      (
        await browserGraphQLRequest(
          rotateWidgetInstallation,
          { community, publicId },
          { accountScope },
        )
      ).rotateWidgetInstallation,
    onSuccess: (installation) => {
      cache.setQueryData(key, installation)
      setNotice('recopy')
    },
  })
  const busy = save.isPending || rotate.isPending
  const installation = settings.data
  const error = settings.error || save.error || rotate.error

  return (
    <section className={s.section}>
      {settings.isPending && <p role='status'>{t('dsb.widget.install.loading')}</p>}
      {error && <p role='alert'>{error.message}</p>}
      {settings.isSuccess && (
        <form
          className={s.form}
          key={JSON.stringify([
            installation?.captureEnvironment,
            installation?.urlQueryAllowlist,
            installation?.siteName,
            installation?.enabled,
            installation?.allowedOrigins,
            installation?.appearance,
          ])}
          onSubmit={(event) => {
            event.preventDefault()
            rotate.reset()
            setNotice(null)
            save.mutate(new FormData(event.currentTarget))
          }}
        >
          <label className={s.field}>
            {t('dsb.widget.install.site_name')}
            <input
              name='siteName'
              className={s.input}
              maxLength={80}
              disabled={busy}
              defaultValue={installation?.siteName ?? ''}
            />
          </label>
          <label className={s.field}>
            {t('dsb.widget.install.origins')}
            <textarea
              name='origins'
              className={s.input}
              rows={3}
              required
              disabled={busy}
              placeholder='https://example.com'
              defaultValue={installation?.allowedOrigins.join('\n') ?? ''}
            />
          </label>
          <p className={s.hint}>{t('dsb.widget.install.origins_hint')}</p>
          <label className={s.field}>
            {t('dsb.widget.install.query_keys')}
            <textarea
              name='queryKeys'
              className={s.input}
              rows={2}
              disabled={busy}
              defaultValue={installation?.urlQueryAllowlist.join('\n') ?? ''}
            />
          </label>
          <label className={s.check}>
            <input
              name='captureEnvironment'
              type='checkbox'
              disabled={busy}
              defaultChecked={installation?.captureEnvironment ?? false}
            />
            {t('dsb.widget.install.capture_environment')}
          </label>
          <label className={s.check}>
            <input
              name='enabled'
              type='checkbox'
              disabled={busy}
              defaultChecked={installation?.enabled ?? true}
            />
            {t('dsb.widget.install.enabled')}
          </label>
          {installation && (
            <AppearanceFields appearance={installation.appearance} loaderUrl={loaderUrl} />
          )}
          <div className={s.actions}>
            <Button type='submit' size='small' disabled={busy}>
              {t('dsb.widget.install.save')}
            </Button>
            {installation && (
              <RotateButton
                disabled={busy}
                onRotate={() => {
                  save.reset()
                  setNotice(null)
                  rotate.mutate(installation.publicId)
                }}
              />
            )}
          </div>
        </form>
      )}
      {notice && (
        <p role='status'>
          {t(notice === 'saved' ? 'dsb.widget.install.saved' : 'dsb.widget.install.recopy')}
        </p>
      )}
      {installation && (
        <>
          {!installation.enabled && <p className={s.hint}>{t('dsb.widget.install.disabled')}</p>}
          <CodeArea publicId={installation.publicId} loaderUrl={loaderUrl} />
        </>
      )}
    </section>
  )
}
