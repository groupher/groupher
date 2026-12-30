import { createContext, useContext } from 'react'

export const DocsCollectionContext = createContext<string | null>(null)

/** 读取当前编辑器已选集合，禁止未选定时发起写入。 */
export default function useCollectionId(): string {
  const collectionId = useContext(DocsCollectionContext)
  if (!collectionId) throw new Error('A Docs collection is required')
  return collectionId
}
