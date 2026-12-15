import { useMutation, useQueryClient } from '@tanstack/react-query'
import { useRouter } from '@tanstack/react-router'
import { useState, type SubmitEvent } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import Link from '~/platform/Link'
import { invalidatePrefix } from '~/query/invalidation'
import useAccount from '~/stores/account/hooks'

import { productHref, type ProductType, productTypes } from './product'
import { commitMcpFindingProductLink, previewMcpFindingProductLink } from './queries'
import useSalon from './salon'

type ProductInput = {
  findingId: string
  community: string
  productType: ProductType
  targetRef?: string
}
type Preview = {
  input: ProductInput
  commandId: string
  title: string
  body: string
  previewToken: string
}

export default function FindingProductLink({ findingId }: { findingId: string }) {
  const s = useSalon()
  const { t } = useTrans()
  const { accountScope } = useAccount()
  const client = useQueryClient()
  const { origin } = useRouter()
  const [productType, setProductType] = useState<ProductType>('FEEDBACK_POST')
  const [draft, setDraft] = useState<Preview>()
  const preview = useMutation({
    mutationFn: async (input: ProductInput) => {
      const { previewMcpFindingProductLink: result } = await browserGraphQLRequest(
        previewMcpFindingProductLink,
        input,
        { accountScope: accountScope ?? undefined },
      )
      if (!result) throw new Error('Missing product preview')
      return { input, commandId: crypto.randomUUID(), ...result }
    },
    onSuccess: setDraft,
  })
  const commit = useMutation({
    mutationFn: async (item: Preview) => {
      const { commitMcpFindingProductLink: result } = await browserGraphQLRequest(
        commitMcpFindingProductLink,
        { ...item.input, commandId: item.commandId, previewToken: item.previewToken },
        { accountScope: accountScope ?? undefined },
      )
      if (!result) throw new Error('Missing product link')
      return result
    },
    onSuccess: () => invalidatePrefix(client, ['platform-mcp-finding', accountScope, findingId]),
  })
  const result = commit.data
  const busy = preview.isPending || commit.isPending
  const safeHref = draft && productHref(result?.href, draft.input.productType, origin)

  function clearPreview() {
    setDraft(undefined)
    preview.reset()
    commit.reset()
  }

  function submit(event: SubmitEvent<HTMLFormElement>) {
    event.preventDefault()
    const data = new FormData(event.currentTarget)
    const community = String(data.get('community') ?? '').trim()
    const targetRef = String(data.get('targetRef') ?? '').trim() || undefined
    if (!community || (productType !== 'FEEDBACK_POST' && !targetRef)) return
    clearPreview()
    preview.mutate({ findingId, community, productType, targetRef })
  }

  return (
    <section className='space-y-3' aria-labelledby='mcp-finding-product-link'>
      <h3 id='mcp-finding-product-link' className={s.title}>
        {t('mcp_insights.product_link')}
      </h3>
      <form className={s.controls} onSubmit={submit} onChange={clearPreview}>
        <label className={s.label}>
          {t('mcp_insights.community')}
          <input name='community' className={s.input} maxLength={128} required disabled={busy} />
        </label>
        <label className={s.label}>
          {t('mcp_insights.product_type')}
          <select
            name='productType'
            className={s.input}
            value={productType}
            disabled={busy}
            onChange={(event) => {
              const selected = productTypes.find(([value]) => value === event.target.value)
              if (selected) setProductType(selected[0])
            }}
          >
            {productTypes.map(([value, label]) => (
              <option key={value} value={value}>
                {t(`mcp_insights.${label}`)}
              </option>
            ))}
          </select>
        </label>
        {productType !== 'FEEDBACK_POST' && (
          <label className={s.label}>
            {t('mcp_insights.target_ref')}
            <input
              key={productType}
              name='targetRef'
              className={s.input}
              maxLength={36}
              pattern='[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
              required
              disabled={busy}
            />
          </label>
        )}
        <button type='submit' className={s.button} disabled={busy}>
          {t('mcp_insights.preview')}
        </button>
      </form>
      {preview.isPending && (
        <p role='status' className={s.text}>
          {t('mcp_insights.loading')}
        </p>
      )}
      {preview.isError && (
        <p role='alert' className={s.error}>
          {t('mcp_insights.preview_error')}
        </p>
      )}
      {draft && !result && (
        <div className='space-y-3'>
          <h4 className={s.title}>{draft.title}</h4>
          <pre className={s.code}>{draft.body}</pre>
          <button
            type='button'
            className={s.button}
            disabled={commit.isPending}
            onClick={() => commit.mutate(draft)}
          >
            {t(commit.isPending ? 'mcp_insights.pending' : 'mcp_insights.submit_link')}
          </button>
        </div>
      )}
      {commit.isError && (
        <p role='alert' className={s.error}>
          {t('mcp_insights.link_error')}
        </p>
      )}
      {result && (
        <p role='status' className={s.text}>
          {safeHref ? (
            <Link className={s.link} href={safeHref} navigation='document'>
              {t('mcp_insights.open_link')}
            </Link>
          ) : (
            result.targetRef
          )}
        </p>
      )}
    </section>
  )
}
