import { graphql } from '~/graphql/authoring'

export const widgetInstallation = graphql(`
  query WidgetInstallation($community: String!) {
    widgetInstallation(community: $community) {
      publicId
      enabled
      allowedOrigins
    }
  }
`)

export const saveWidgetInstallation = graphql(`
  mutation SaveWidgetInstallation(
    $community: String!
    $enabled: Boolean!
    $allowedOrigins: [String!]!
  ) {
    saveWidgetInstallation(
      community: $community
      enabled: $enabled
      allowedOrigins: $allowedOrigins
    ) {
      publicId
      enabled
      allowedOrigins
    }
  }
`)

export const rotateWidgetInstallation = graphql(`
  mutation RotateWidgetInstallation($community: String!, $publicId: String!) {
    rotateWidgetInstallation(community: $community, publicId: $publicId) {
      publicId
      enabled
      allowedOrigins
    }
  }
`)
