import useTrans from '~/hooks/useTrans'

import type { TComparison } from './spec'

const parts = {
  body: 'dsb.doc.bulk_import.job.body',
  navigation: 'dsb.doc.bulk_import.job.navigation',
  assets: 'dsb.doc.bulk_import.job.assets',
} as const

export default function Comparison({ comparison }: { comparison: TComparison }) {
  const { t } = useTrans()
  if (!Object.values(comparison).some((part) => part.base || part.local)) return null
  return (
    <details>
      <summary>{t('dsb.doc.bulk_import.job.compare')}</summary>
      <table>
        <thead>
          <tr>
            <th>{t('dsb.doc.bulk_import.job.part')}</th>
            <th>{t('dsb.doc.bulk_import.job.base')}</th>
            <th>{t('dsb.doc.bulk_import.job.source')}</th>
            <th>{t('dsb.doc.bulk_import.job.local')}</th>
          </tr>
        </thead>
        <tbody>
          {(Object.keys(parts) as (keyof typeof parts)[]).map((key) => {
            const { base, source, local } = comparison[key]
            const values = [base, source, local]
            return (
              <tr key={key}>
                <th>{t(parts[key])}</th>
                {values.map((value, index) => (
                  <td key={index}>
                    {value
                      ? t('dsb.doc.bulk_import.job.version') + ' ' + (values.indexOf(value) + 1)
                      : t('dsb.doc.bulk_import.job.absent')}
                  </td>
                ))}
              </tr>
            )
          })}
        </tbody>
      </table>
    </details>
  )
}
