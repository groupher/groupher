'use client'

import type { FC } from 'react'

import { DocsCollectionContext } from './collection'
import EditorContent from './EditorContent'
import DocsEditorStoreProvider from './store/provider'

const Editor: FC<{ collectionId: string }> = ({ collectionId }) => (
  <DocsCollectionContext.Provider key={collectionId} value={collectionId}>
    <DocsEditorStoreProvider>
      <EditorContent />
    </DocsEditorStoreProvider>
  </DocsCollectionContext.Provider>
)

export default Editor
