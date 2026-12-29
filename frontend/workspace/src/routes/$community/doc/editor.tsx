import { createFileRoute } from '@tanstack/react-router'
import CommunityAccessDenied from '@workspace/components/CommunityAccessDenied'
import DocEditorRoutePage from '@workspace/components/DocEditorRoutePage'
import EditorLayout from '@workspace/components/layouts/doc.editor'
import { loadDocEditorData } from '@workspace/server/doc-editor'
import { validateDocEditorSearch } from '@workspace/utils/route-search'

export const Route = createFileRoute('/$community/doc/editor')({
  staleTime: 60_000,
  validateSearch: validateDocEditorSearch,
  loaderDeps: ({ search }) => ({
    docId: search.docId,
  }),
  loader: ({ deps, params }) =>
    loadDocEditorData({
      data: {
        community: params.community,
        docId: deps.docId ?? null,
      },
    }),
  component: DocEditorPage,
})

function DocEditorPage() {
  const initialData = Route.useLoaderData()

  if (initialData.accessDenied) {
    return (
      <EditorLayout>
        <CommunityAccessDenied />
      </EditorLayout>
    )
  }

  return (
    <EditorLayout>
      <DocEditorRoutePage />
    </EditorLayout>
  )
}
