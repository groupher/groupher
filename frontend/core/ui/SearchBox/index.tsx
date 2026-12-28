/*
 *
 * SearchBox
 *
 */

import * as Icon from '@groupher/icons/site'
import { type FC, useState } from 'react'

import type { TSpace } from '~/spec'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import Modal from '~/ui/Modal'

import useSalon from './salon'
import SearchResults from './SearchResults'

type TProps = {
  testid?: string
} & TSpace

const SearchBox: FC<TProps> = ({ testid = 'search-box', ...spacing }) => {
  const s = useSalon({ ...spacing })

  const { slug } = useCommunity()
  const { accountScope } = useAccount()
  const [open, setOpen] = useState(false)
  const close = () => setOpen(false)

  return (
    <>
      <button
        type='button'
        data-testid={testid}
        className={s.wrapper}
        onClick={() => setOpen(true)}
      >
        <Icon.MagnifyingGlass className={s.icon} />
        <div className={s.text}>搜索内容</div>
      </button>
      {open && (
        <Modal show showCloseBtn onClose={close}>
          <SearchResults
            key={JSON.stringify([slug, accountScope])}
            community={slug}
            accountScope={accountScope}
            onClose={close}
          />
        </Modal>
      )}
    </>
  )
}

export default SearchBox
