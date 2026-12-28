export {
  CreateArticleDocument as createArticle,
  CreateAndPublishArticleDocument as createAndPublishArticle,
} from './generated/graphql'
import { graphql } from '~/graphql/authoring'

export const saveWorkingCopy = graphql(`
  "Save one Article WorkingCopy patch at its current revision"
  mutation SaveWorkingCopy(
    $articleId: ID!
    $workingCopyId: ID!
    $community: String!
    $commandId: ID!
    $itemEdits: [WidgetItemEditInput!]
    $annotationNotes: [AnnotationNoteEditInput!]
    $revision: Int!
    $title: String
    $digest: String
    $slug: String
    $bodyBag: ArtimentBodyBagInput!
    $tagIds: [ID]
    $copyRight: String
    $linkAddr: String
    $subtitle: String
    $templateKey: String
    $coverUrl: String
    $coverUrlDark: String
  ) {
    saveWorkingCopy(
      articleId: $articleId
      workingCopyId: $workingCopyId
      community: $community
      commandId: $commandId
      itemEdits: $itemEdits
      annotationNotes: $annotationNotes
      revision: $revision
      title: $title
      digest: $digest
      slug: $slug
      bodyBag: $bodyBag
      tagIds: $tagIds
      copyRight: $copyRight
      linkAddr: $linkAddr
      subtitle: $subtitle
      templateKey: $templateKey
      coverUrl: $coverUrl
      coverUrlDark: $coverUrlDark
    ) {
      id
      articleId
      scopeType
      scopeId
      revision
      title
      digest
      slug
      bodyJson
      bodyMarkdown
      bodyHtml
      bodyMarkdownToc
      bodyPlainText
      bodyThumbnail
      tagIds
      threadFields
    }
  }
`)
