import useTrans from '~/hooks/useTrans'

export default function CredentialError({
  retry,
  pending,
}: {
  retry?: () => void
  pending?: boolean
}) {
  const { t } = useTrans()

  return (
    <span role='alert' className='text-digest flex flex-wrap items-center gap-2 text-sm'>
      {t(retry ? 'dsb.credentials.load_failed' : 'dsb.credentials.change_failed')}
      {retry && (
        <button type='button' className='text-title underline' disabled={pending} onClick={retry}>
          {t('dsb.credentials.retry')}
        </button>
      )}
    </span>
  )
}
