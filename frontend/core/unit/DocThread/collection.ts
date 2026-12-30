import { createContext, useContext } from 'react'

type TCollection = { id: string; title: string; slug: string }

export const DocCollectionContext = createContext<{
  selected: TCollection
  collections: readonly TCollection[]
} | null>(null)

/** 读取当前公开目录的选定集合与可用入口。 */
export function useDocCollection() {
  const context = useContext(DocCollectionContext)
  if (!context) throw new Error('Docs collection is required')
  return context
}
