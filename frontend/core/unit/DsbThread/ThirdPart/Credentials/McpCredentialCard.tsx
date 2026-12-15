import type { ReactNode } from 'react'

import useTrans from '~/hooks/useTrans'
import type { PagedCredentialsQuery } from '~/lib/graphql/generated/graphql'

type Credential = PagedCredentialsQuery['pagedCredentials']['entries'][number]

export default function McpCredentialCard({
  credential,
  state,
  actions,
  children,
}: {
  credential: Credential
  state: 'active' | 'expired' | 'revoked'
  actions: ReactNode
  children: ReactNode
}) {
  const { t } = useTrans()
  const oauth = credential.type === 'OAUTH'
  const status = t(`dsb.mcp.${state}`)

  return (
    <article className='border-divider min-w-0 overflow-hidden rounded-xl border'>
      <div className='flex flex-wrap items-start justify-between gap-4 px-4 py-4 sm:px-5'>
        <div className='min-w-0 space-y-2'>
          <div className='flex flex-wrap items-center gap-x-3 gap-y-1'>
            <h3 className='text-title text-base font-semibold break-all'>{credential.name}</h3>
            <span className='text-digest text-xs'>{oauth ? 'OAuth' : t('dsb.mcp.manual')}</span>
            <span className='bg-hoverBg text-title rounded-full px-2.5 py-1 text-xs font-medium'>
              {status}
            </span>
          </div>
          <ul className='text-digest flex flex-wrap items-center gap-2 text-sm'>
            {credential.grants.length > 0 ? (
              credential.grants.map((grant) => (
                <li className='border-divider rounded-md border px-2 py-0.5' key={grant.id}>
                  {grant.community.slug}
                </li>
              ))
            ) : (
              <li>{t('dsb.mcp.identity_scope')}</li>
            )}
          </ul>
        </div>
        <div className='flex flex-wrap items-center gap-2'>{actions}</div>
      </div>

      <details className='border-divider border-t px-4 sm:px-5'>
        <summary className='text-digest hover:text-title cursor-pointer py-3 text-sm font-medium'>
          {t('dsb.mcp.details')}
        </summary>
        <div className='space-y-4 pb-4'>
          <dl className='text-digest grid gap-x-5 gap-y-3 text-sm sm:grid-cols-2'>
            <div>
              <dt>{t('dsb.mcp.issuer')}</dt>
              <dd className='text-title break-all'>{credential.issuer.login}</dd>
            </div>
            {oauth && (
              <div>
                <dt>{t('dsb.mcp.authorization_id')}</dt>
                <dd className='text-title'>#{credential.id}</dd>
              </div>
            )}
            {credential.prefix && (
              <div>
                <dt>{t('dsb.mcp.token_prefix')}</dt>
                <dd className='text-title font-mono'>{credential.prefix}…</dd>
              </div>
            )}
            <div>
              <dt>{t('dsb.mcp.issued')}</dt>
              <dd className='text-title'>
                <time dateTime={credential.issuedAt}>
                  {new Date(credential.issuedAt).toLocaleString()}
                </time>
              </dd>
            </div>
            <div>
              <dt>{t('dsb.mcp.expires')}</dt>
              <dd className='text-title'>
                <time dateTime={credential.expiresAt}>
                  {new Date(credential.expiresAt).toLocaleString()}
                </time>
              </dd>
            </div>
            {oauth && (
              <div>
                <dt>{t('dsb.mcp.last_used')}</dt>
                <dd className='text-title'>
                  {credential.lastUsedAt ? (
                    <time dateTime={credential.lastUsedAt}>
                      {new Date(credential.lastUsedAt).toLocaleString()}
                    </time>
                  ) : (
                    t('dsb.mcp.unused')
                  )}
                </dd>
              </div>
            )}
          </dl>
          {children}
        </div>
      </details>
    </article>
  )
}
