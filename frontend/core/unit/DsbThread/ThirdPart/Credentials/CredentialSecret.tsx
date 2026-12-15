import useClipboard from '~/hooks/useClipboard'
import useTrans from '~/hooks/useTrans'

export default function CredentialSecret({
  secret,
  tPrefix,
}: {
  secret: string
  tPrefix: 'dsb.api_tokens' | 'dsb.mcp'
}) {
  const { t } = useTrans()
  const [clipboard, copy] = useClipboard()
  return (
    <>
      {clipboard.error && <p role='alert'>{clipboard.error.message}</p>}

      <label>
        {t(`${tPrefix}.copy_once`)}{' '}
        <input readOnly value={secret} onFocus={(event) => event.target.select()} />
      </label>

      <button type='button' onClick={() => void copy(secret)}>
        {t(clipboard.value === secret ? `${tPrefix}.copied` : `${tPrefix}.copy`)}
      </button>
    </>
  )
}
