import { graphql } from '~/graphql/authoring'

export const widgetInstallation = graphql(`
  query WidgetInstallation($community: String!) {
    widgetInstallation(community: $community) {
      publicId
      enabled
      allowedOrigins
      siteName
      captureEnvironment
      urlQueryAllowlist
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
    $captureEnvironment: Boolean
    $urlQueryAllowlist: [String!]
    $siteName: String
    $theme: String!
    $wallpaper: String!
  ) {
    saveWidgetInstallation(
      community: $community
      enabled: $enabled
      allowedOrigins: $allowedOrigins
      captureEnvironment: $captureEnvironment
      urlQueryAllowlist: $urlQueryAllowlist
      siteName: $siteName
      theme: $theme
      wallpaper: $wallpaper
    ) {
      publicId
      enabled
      allowedOrigins
      siteName
      captureEnvironment
      urlQueryAllowlist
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
      siteName
      captureEnvironment
      urlQueryAllowlist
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
