import { type KeyboardEvent, useMemo } from 'react'

type TTabItem = { key: string; disabled?: boolean }

/** 保持各类 Tabs 相同的禁用项、回绕和首尾选择行为。 */
export default function useTabs<TItem extends TTabItem>(
  items: readonly TItem[],
  activeKey: string,
  onChange: (key: string, item: TItem, index: number) => void,
) {
  const enabledItems = useMemo(() => items.filter((item) => !item.disabled), [items])
  const renderActiveKey = enabledItems.some((item) => item.key === activeKey)
    ? activeKey
    : enabledItems[0]?.key

  const handleChange = (index: number) => {
    const item = items[index]
    if (!item || item.disabled || item.key === activeKey) return

    onChange(item.key, item, index)
  }

  const moveFocus = (direction: 1 | -1, currentIndex: number) => {
    if (enabledItems.length <= 1) return

    const currentKey = items[currentIndex]?.key
    const currentEnabledIndex = enabledItems.findIndex((item) => item.key === currentKey)
    const fallbackIndex = enabledItems.findIndex((item) => item.key === renderActiveKey)
    const startIndex = currentEnabledIndex >= 0 ? currentEnabledIndex : Math.max(fallbackIndex, 0)
    const nextEnabledIndex = (startIndex + direction + enabledItems.length) % enabledItems.length
    const nextItem = enabledItems[nextEnabledIndex]
    const nextIndex = items.findIndex((item) => item.key === nextItem.key)

    if (nextIndex >= 0) {
      handleChange(nextIndex)
    }
  }

  const handleKeyDown = (
    event: Pick<KeyboardEvent<HTMLButtonElement>, 'key' | 'preventDefault'>,
    index: number,
  ) => {
    switch (event.key) {
      case 'ArrowRight':
      case 'ArrowDown': {
        event.preventDefault()
        moveFocus(1, index)
        break
      }
      case 'ArrowLeft':
      case 'ArrowUp': {
        event.preventDefault()
        moveFocus(-1, index)
        break
      }
      case 'Home': {
        event.preventDefault()
        const firstEnabledIndex = items.findIndex((item) => !item.disabled)
        if (firstEnabledIndex >= 0) handleChange(firstEnabledIndex)
        break
      }
      case 'End': {
        event.preventDefault()
        const lastEnabledIndex = [...items].reverse().findIndex((item) => !item.disabled)
        if (lastEnabledIndex >= 0) handleChange(items.length - 1 - lastEnabledIndex)
        break
      }
      default:
    }
  }

  return { renderActiveKey, handleChange, handleKeyDown }
}
