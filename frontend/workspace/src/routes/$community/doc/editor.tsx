import { createFileRoute } from '@tanstack/react-router'
import CommunityAccessDenied from '@workspace/components/CommunityAccessDenied'
import DocEditorRoutePage from '@workspace/components/DocEditorRoutePage'
import EditorLayout from '@workspace/components/layouts/doc.editor'
import { loadDocEditorData } from '@workspace/server/doc-editor'
import { validateDocEditorSearch } from '@workspace/utils/route-search'

import useTrans from '~/hooks/useTrans'
import QueueReview from '~/unit/DsbThread/CMS/Docs/ActionSnackbar/Publication/QueueReview'
import { DocsCollectionContext } from '~/unit/DsbThread/CMS/Docs/Editor/collection'

export const Route = createFileRoute('/$community/doc/editor')({
  staleTime: 60_000,
  validateSearch: validateDocEditorSearch,
  loaderDeps: ({ search }) => ({
    collection: search.collection,
    docId: search.docId,
  }),
  loader: ({ context, deps, params }) =>
    loadDocEditorData({
      data: {
        community: params.community,
        collectionId: context.docs.collectionId,
        docId: deps.docId ?? null,
      },
    }),
  component: DocEditorPage,
})

function DocEditorPage() {
  const { t } = useTrans()
  const initialData = Route.useLoaderData()
  const { community } = Route.useParams()
  const { docs } = Route.useRouteContext()

  if (initialData.accessDenied) {
    return (
      <EditorLayout>
        <CommunityAccessDenied
          message={
            initialData.missingPreview ? t('dsb.doc.publication.preview_required') : undefined
          }
        />
      </EditorLayout>
    )
  }

  return (
    <EditorLayout>
      {initialData.reviewOnly ? (
        <DocsCollectionContext.Provider value={docs.collectionId}>
          <QueueReview key={docs.collectionId} community={community} />
        </DocsCollectionContext.Provider>
      ) : (
        <DocEditorRoutePage collectionId={docs.collectionId} />
      )}
    </EditorLayout>
  )
}
