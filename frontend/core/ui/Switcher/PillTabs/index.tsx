'use client'

import { type FC, memo } from 'react'

import SIZE from '~/constant/size'
import { cn } from '~/css'

import useSalon from '../salon/pill_tabs'
import useTabs from '../useTabs'
import type { TProps } from './spec'
import TabItem from './TabItem'

const PillTabs: FC<TProps> = ({
  items,
  activeKey,
  onChange = console.log,
  className,
  itemClassName,
  size = SIZE.MEDIUM,
  ...spacing
}) => {
  const s = useSalon({ ...spacing })
  const { renderActiveKey, handleChange, handleKeyDown } = useTabs(items, activeKey, onChange)

  return (
    <div role='tablist' aria-orientation='horizontal' className={cn(s.wrapper, className)}>
      <div className={s.nav}>
        {items.map((item, index) => (
          <TabItem
            key={item.key}
            item={item}
            index={index}
            active={item.key === renderActiveKey}
            size={size}
            itemClassName={itemClassName}
            onClick={handleChange}
            onKeyDown={handleKeyDown}
          />
        ))}
      </div>
    </div>
  )
}

export type { TPillTabItem } from './spec'
export default memo(PillTabs)
