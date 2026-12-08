import { graphql } from '~/graphql/authoring'

export const widgetInstallation = graphql(`
  query WidgetInstallation($community: String!) {
    widgetInstallation(community: $community) {
      publicId
      enabled
      allowedOrigins
      appearance {
        theme
        wallpaper
        accentLight
        accentDark
        inkLight
        inkDark
      }
    }
  }
`)

export const saveWidgetInstallation = graphql(`
  mutation SaveWidgetInstallation(
    $community: String!
    $enabled: Boolean!
    $allowedOrigins: [String!]!
    $theme: String!
    $wallpaper: String!
  ) {
    saveWidgetInstallation(
      community: $community
      enabled: $enabled
      allowedOrigins: $allowedOrigins
      theme: $theme
      wallpaper: $wallpaper
    ) {
      publicId
      enabled
      allowedOrigins
      appearance {
        theme
        wallpaper
        accentLight
        accentDark
        inkLight
        inkDark
      }
    }
  }
`)

export const rotateWidgetInstallation = graphql(`
  mutation RotateWidgetInstallation($community: String!, $publicId: String!) {
    rotateWidgetInstallation(community: $community, publicId: $publicId) {
      publicId
      enabled
      allowedOrigins
      appearance {
        theme
        wallpaper
        accentLight
        accentDark
        inkLight
        inkDark
      }
    }
  }
`)
