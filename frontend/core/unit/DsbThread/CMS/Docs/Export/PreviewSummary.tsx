import useTrans from '~/hooks/useTrans'

import type { Preview } from './export'
import useSalon from './salon'

const labels = {
  external_dependency: 'dsb.doc.export.external_dependency',
  capacity: 'dsb.doc.export.capacity',
  unsupported_navigation: 'dsb.doc.export.unsupported_navigation',
  unsupported_content: 'dsb.doc.export.unsupported_content',
  ambiguous_target: 'dsb.doc.export.ambiguous_target',
  rich_text: 'dsb.doc.export.rich_text',
  hidden: 'dsb.doc.export.hidden',
  pin: 'dsb.doc.export.pin',
  shared: 'dsb.doc.export.shared',
  images: 'dsb.doc.export.images',
  links: 'dsb.doc.export.links',
  external_excluded: 'dsb.doc.export.external_excluded',
} as const

export default function PreviewSummary({ preview }: { preview: Preview }) {
  const { t } = useTrans()
  const s = useSalon()
  return (
    <div className={s.section} role='status'>
      <div className={s.row}>
        <span>
          {t('dsb.doc.export.collections')} {preview.collectionCount}
        </span>
        <span>
          {t('dsb.doc.export.pages')} {preview.pageCount}
        </span>
        <span>
          {t('dsb.doc.export.contents')} {preview.contentCount}
        </span>
        <span>
          {t('dsb.doc.export.assets')} {preview.assetCount}
        </span>
      </div>
      {(['dependencies', 'blockers', 'losses'] as const).map((group) =>
        preview[group].length > 0 ? (
          <div key={group} className={group === 'blockers' ? s.error : s.description}>
            <h3>{t(`dsb.doc.export.${group}`)}</h3>
            <ul>
              {preview[group].map(({ code, count }) => (
                <li key={code}>
                  {Object.hasOwn(labels, code) ? t(labels[code as keyof typeof labels]) : code} ·{' '}
                  {count}
                </li>
              ))}
            </ul>
          </div>
        ) : null,
      )}
    </div>
  )
}
