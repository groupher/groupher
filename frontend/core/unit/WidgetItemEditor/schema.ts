import { graphql } from '~/graphql/authoring'

export const widgetEditorItems = graphql(`
  query WidgetEditorItems($target: WidgetEditorTarget!) {
    widgetEditorItems(target: $target) {
      id
      itemType
      label
      region
    }
  }
`)

export const createWidgetEditUpload = graphql(`
  mutation CreateWidgetEditUpload(
    $target: WidgetEditorTarget!
    $itemType: WidgetItemType!
    $id: ID!
    $commandId: ID!
    $file: CommunityAssetUploadFileInput!
  ) {
    createWidgetEditUpload(
      target: $target
      itemType: $itemType
      id: $id
      commandId: $commandId
      file: $file
    ) {
      uploadRef
      assetPublicRef
      capability
      endpoint
    }
  }
`)
