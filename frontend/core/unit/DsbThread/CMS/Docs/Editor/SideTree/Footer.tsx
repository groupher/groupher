import TrashSVG from '@groupher/icons/site/Delete'
import FileImageSVG from '@groupher/icons/site/FileImage'
import { useCallback, useState, type FC } from 'react'

import useTrans from '~/hooks/useTrans'
import useCommunity from '~/stores/community/hooks'

import useSalon from './salon/footer'
import type { TDocTreeTrashItem, TSideTreeTab } from './spec'
import TrashDrawer from './TrashDrawer'

type TProps = {
  pageInfo?: import('~/spec').TGraphQLPagiPageInfo
  onPageChange?: (page: number) => void
  error?: string | null
  baseRevision: number | null
  queueRevision: number | null
  tabs: TSideTreeTab[]
  trashItems: TDocTreeTrashItem[]
  trashLoading: boolean
  onReloadTrash: () => void
  onRestored: () => void
}

const Footer: FC<TProps> = ({
  pageInfo,
  onPageChange,
  error,
  baseRevision,
  queueRevision,
  tabs,
  trashItems,
  trashLoading,
  onReloadTrash,
  onRestored,
}) => {
  const s = useSalon()
  const { t } = useTrans()
  const { slug: community } = useCommunity()
  const [trashVisible, setTrashVisible] = useState(false)
  const trashCount =
    pageInfo?.__typename === 'OffsetPageInfo' ? pageInfo.totalCount : trashItems.length
  const trashLabel = t('dsb.cms.docs.side_tree.footer.trash')
  const assetsLabel = t('dsb.cms.docs.side_tree.footer.assets')
  const openTrash = useCallback(() => {
    onReloadTrash()
    setTrashVisible(true)
  }, [onReloadTrash])
  const closeTrash = useCallback(() => setTrashVisible(false), [])

  return (
    <>
      <footer className={s.wrapper}>
        <div className={s.divider} />
        <div className={s.content}>
          <button
            type='button'
            className={s.iconButton}
            aria-label={trashLabel}
            title={trashLabel}
            onClick={openTrash}
          >
            <span className={s.iconButtonSurface}>
              <TrashSVG className={s.trashIcon} />
              <span className={s.trashText}>{trashLabel}</span>
              <span className={s.count}>{trashCount}</span>
            </span>
          </button>
          <div className={s.grow} />
          <button
            type='button'
            className={s.iconButton}
            aria-label={assetsLabel}
            title={assetsLabel}
          >
            <span className={s.iconButtonSurface}>
              <FileImageSVG className={s.icon} />
              <span className={s.assetsText}>{assetsLabel}</span>
              <span className={s.count}>0</span>
            </span>
          </button>
        </div>
      </footer>
      <TrashDrawer
        pageInfo={pageInfo}
        onPageChange={onPageChange}
        error={error}
        show={trashVisible}
        items={trashItems}
        tabs={tabs}
        loading={trashLoading}
        baseRevision={baseRevision}
        queueRevision={queueRevision}
        community={community}
        onClose={closeTrash}
        onReload={onReloadTrash}
        onRestored={onRestored}
      />
    </>
  )
}

export default Footer
