import * as Icon from '@groupher/icons/site'
import { isEmpty } from 'ramda'
import type { FC } from 'react'

import type { TColorName } from '~/spec'
import useArticle from '~/stores/article/hooks'
import TagNode from '~/ui/TagNode'

import useSalon, { cn } from './salon/tags_item'

type TProps = {
  onClick: () => void
}

const TagsItem: FC<TProps> = ({ onClick }) => {
  const s = useSalon()

  const { article } = useArticle()
  const tags = article?.communityTags ?? []

  if (!isEmpty(tags)) {
    const tag = tags[0]

    return (
      <button type='button' className={s.menuItem} onClick={onClick}>
        <TagNode
          dotRight={1.5}
          dotLeft={2}
          dotTop={1}
          hashLeft='px'
          hashRight={1.5}
          hashSize={3.5}
          color={tag.color as TColorName}
          marker={tag.marker}
          iconLeft='px'
          iconRight={1.5}
          iconSize={3.5}
        />
        <div className={s.tagTitle}>{tag.title}</div>
        {tags.length > 1 && <div className={s.tagCount}>({tags.length})</div>}
        <div className='grow' />
        <Icon.CaretLeft className={cn(s.icon, 'rotate-180')} />
      </button>
    )
  }

  return (
    <button type='button' className={s.menuItem} onClick={onClick}>
      <TagNode dotRight={1.5} dotLeft={2} dotTop={1} hashLeft='px' hashRight={1.5} hashSize={3.5} />
      标签
      <div className='grow' />
      <Icon.CaretLeft className={cn(s.icon, 'rotate-180')} />
    </button>
  )
}

export default TagsItem
