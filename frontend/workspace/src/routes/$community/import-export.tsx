import { createFileRoute } from '@tanstack/react-router'

import useTrans from '~/hooks/useTrans'
import { dsbRoutes, Link } from '~/platform'
import useCommunity from '~/stores/community/hooks'
import Portal from '~/unit/DsbThread/Portal'
import useSalon from '~/unit/DsbThread/salon/placeholder'
import useWorkspaceMenuAccess from '~/unit/DsbThread/SideMenu/useWorkspaceMenuAccess'

export const Route = createFileRoute('/$community/import-export')({
  component: ImportExportPage,
})

function ImportExportPage() {
  const { t } = useTrans()
  const { slug } = useCommunity()
  const { canAccess } = useWorkspaceMenuAccess()
  const s = useSalon()
  return (
    <div className={s.wrapper}>
      <Portal title={t('dsb.workspace.import_export')} />
      <div className='column gap-4'>
        {canAccess('doc/import') && (
          <Link
            route={dsbRoutes.section({ community: slug, section: 'doc/import' })}
            navigation='router'
            preserveSearch
          >
            {t('dsb.menu.doc.import')}
          </Link>
        )}
        <div className={s.holder}>{t('dsb.workspace.import_export_unavailable')}</div>
      </div>
    </div>
  )
}
