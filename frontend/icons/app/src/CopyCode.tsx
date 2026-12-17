import { useState } from 'react'

export default function CopyCode({ value, label = 'JSX' }: { value: string; label?: string }) {
  const [result, setResult] = useState<{ value: string; state: 'copied' | 'error' }>()
  const copyState = result?.value === value ? result.state : undefined
  async function copy() {
    try {
      await navigator.clipboard.writeText(value)
      setResult({ value, state: 'copied' })
    } catch {
      setResult({ value, state: 'error' })
    }
  }
  return (
    <div className='snippet'>
      <div className='snippet-toolbar'>
        <span>{label}</span>
        <button type='button' onClick={copy}>
          复制 {label}
        </button>
      </div>
      <pre>{value}</pre>
      <span className='copy-status' role='status'>
        {copyState === 'copied' && '已复制'}
        {copyState === 'error' && '无法访问剪贴板，可选中文字复制。'}
      </span>
    </div>
  )
}
