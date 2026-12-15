import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import useSalon, { cn } from './salon/fold_box'

type TProps = {
  fold: boolean
  mode: 'article' | 'comment'
  onFold: () => void
  onExpand: () => void
}

const FoldBox: FC<TProps> = ({ fold, onFold, onExpand, mode }) => {
  const s = useSalon({ fold })

  return (
    <button type='button' className={s.wrapper} onClick={() => (fold ? onExpand() : onFold())}>
      {!fold && (
        <div className={cn(s.hint, 'opacity-20', mode === 'article' ? 'text-base' : 'text-sm')}>
          折叠内容
          <Icon.CaretLeft className={cn(s.arrowIcon, 'rotate-180')} />
        </div>
      )}
      {fold && (
        <div className={cn(s.hint, mode === 'article' ? 'text-base' : 'text-sm')}>
          展开全部
          <Icon.CaretLeft className={s.arrowIcon} />
        </div>
      )}
    </button>
  )
}

export default FoldBox
