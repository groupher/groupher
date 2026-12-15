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
  const mcp = tPrefix === 'dsb.mcp'
  const [clipboard, copy] = useClipboard()
  return (
    <>
      {clipboard.error && <p role='alert'>{clipboard.error.message}</p>}

      <label className={mcp ? 'text-digest block space-y-2 text-sm' : undefined}>
        {t(`${tPrefix}.copy_once`)}{' '}
        <input
          className={
            mcp
              ? 'border-divider text-title block w-full rounded-lg border bg-transparent p-2 font-mono'
              : undefined
          }
          readOnly
          value={secret}
          onFocus={(event) => event.target.select()}
        />
      </label>

      <button
        className={
          mcp ? 'bg-hoverBg text-title hover:bg-divider rounded-lg px-4 py-2 text-sm' : undefined
        }
        type='button'
        onClick={() => void copy(secret)}
      >
        {t(clipboard.value === secret ? `${tPrefix}.copied` : `${tPrefix}.copy`)}
      </button>
    </>
  )
}
