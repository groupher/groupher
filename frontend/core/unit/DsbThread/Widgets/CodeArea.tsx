import useClipboard from '~/hooks/useClipboard'
import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'

import useSalon from './salon'

export default function CodeArea({ publicId, loaderUrl }: { publicId: string; loaderUrl: string }) {
  const s = useSalon()
  const { t } = useTrans()
  const [clipboard, copy] = useClipboard()
  const snippet = `<button type="button" data-groupher-trigger>${t('dsb.widget.install.trigger')}</button>
<script defer src="${loaderUrl}" data-widget-id="${publicId}" data-trigger="custom"></script>`

  return (
    <section className={s.form}>
      <h3>{t('dsb.widget.install.code')}</h3>
      <p className={s.hint}>{t('dsb.widget.install.code_hint')}</p>
      <pre className={s.code}>
        <code>{snippet}</code>
      </pre>
      <Button ghost size='small' onClick={() => void copy(snippet)}>
        {t(clipboard.value === snippet ? 'dsb.widget.install.copied' : 'dsb.widget.install.copy')}
      </Button>
      {clipboard.error && <p role='alert'>{clipboard.error.message}</p>}
    </section>
  )
}
