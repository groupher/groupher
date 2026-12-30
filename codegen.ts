import type { CodegenConfig } from '@graphql-codegen/cli'

export const sharedDocuments = [
  'backend/api/sdk/gql/{admin,article,comment,community,user}/*.gql',
  'frontend/core/schemas/pages/user.ts',
  'frontend/core/schemas/pages/passport.ts',
  'frontend/core/schemas/pages/user.fragments.ts',
  'frontend/core/schemas/pages/article.fragments.ts',
  'frontend/core/schemas/pages/articleStats.ts',
  'frontend/core/schemas/pages/post.ts',
  'frontend/core/schemas/pages/search.ts',
  'frontend/core/schemas/pages/blog.ts',
  'frontend/core/schemas/pages/ticket.ts',
  'frontend/core/schemas/pages/ticket-operation.generated.ts',
  'frontend/core/schemas/pages/ticketFeedback.ts',
  'frontend/core/schemas/pages/changelog.ts',
  'frontend/core/schemas/pages/doc.ts',
  'frontend/core/schemas/pages/doc.fragments.ts',
  'frontend/core/schemas/pages/docCollectionManagement.ts',
  'frontend/core/schemas/pages/community.ts',
  'frontend/core/schemas/pages/postSubscription.ts',
  'frontend/core/schemas/pages/postTopics.ts',
  'frontend/core/schemas/pages/action.ts',
  'frontend/core/schemas/pages/misc.ts',
  'frontend/core/schemas/pages/credentials.ts',
  'frontend/core/schemas/pages/widgetInstallation.ts',
  'frontend/core/schemas/pages/press.ts',
  'frontend/core/schemas/pages/activity.ts',
  'frontend/core/unit/AboutThread/schema.ts',
  'frontend/core/unit/ChangelogThread/schema.ts',
  'frontend/core/unit/CoverEditor/schema.ts',
  'frontend/core/unit/RichEditor/schema.ts',
  'frontend/core/unit/DsbThread/Analysis/WebOverview/schema.ts',
  'frontend/core/unit/DsbThread/Analysis/WebOverview/server.ts',
  'frontend/core/unit/DsbThread/Analysis/RealtimeOnline/schema.ts',
  'frontend/core/unit/DsbThread/schema/admins.ts',
  'frontend/core/unit/DsbThread/schema/coAuthors.ts',
  'frontend/core/unit/DsbThread/Appearance/Theme/schema.ts',
  'frontend/core/unit/DsbThread/schema/appearance.ts',
  'frontend/core/unit/DsbThread/schema/assets.ts',
  'frontend/core/unit/DsbThread/schema/content.ts',
  'frontend/core/unit/KanbanThread/schema.ts',
  'frontend/core/unit/KanbanThread/fragments.ts',
  'frontend/core/unit/DocThread/schema.ts',
  'frontend/core/unit/DocCovers/schema.ts',
  'frontend/core/unit/DocCovers/fragments.ts',
  'frontend/core/unit/DocThread/schema.ts',
  'frontend/core/unit/AlertWall/schema.ts',
  'frontend/core/unit/ReviewBot/schema.ts',
  'frontend/core/unit/CMSReview/schema.ts',
  'frontend/core/unit/ArticleSettingMenu/schema.ts',
  'frontend/core/unit/ArticleSettingMenu/fragments.ts',
  'frontend/core/unit/Comments/schema.ts',
  'frontend/core/unit/Comments/fragments.ts',
  'frontend/core/unit/DsbThread/Appearance/Wallpaper/schema.ts',
  'frontend/core/unit/DsbThread/schema/docs.ts',
  'frontend/core/unit/DsbThread/CMS/Docs/ActionSnackbar/Publication/schema.ts',
  'frontend/core/unit/DsbThread/schema/fragments.ts',
  'frontend/core/unit/DsbThread/schema/integrations.ts',
  'frontend/core/unit/DsbThread/schema/settings.ts',
  'frontend/core/unit/DsbThread/schema/shell.ts',
  'frontend/core/unit/DsbThread/schema/tags.ts',
  'frontend/core/lib/graphql/content-publisher.ts',
  'frontend/core/unit/PostThread/schema.ts',
  'frontend/core/unit/WidgetItemEditor/schema.ts',
  'frontend/core/unit/DsbThread/CMS/Docs/Import/schema.ts',
  'frontend/core/unit/DsbThread/CMS/Docs/Import/fragments.ts',
  'frontend/core/query/viewer.ts',
  'frontend/core/query/inbox.ts',
  'frontend/core/query/memberPreview.ts',
  'frontend/core/query/viewTracker.ts',
  'frontend/core/query/mentionsGraph.ts',
  'frontend/core/query/articleActivity.ts',
  'frontend/core/query/mutation/article.ts',
  'frontend/core/query/mutation/article/schema.ts',
  'frontend/apply/src/lib/graphql-documents.ts',
]

export const monitorDocuments = [
  'frontend/core/schemas/pages/logger.ts',
  'frontend/workspace/src/features/mcp-insights/queries.ts',
  'frontend/workspace/src/features/monitor/queries.ts',
]

const clientPreset = {
  preset: 'client',
  config: { scalars: { DateTime: 'string', UUID: 'string' }, useTypeImports: true },
  presetConfig: { fragmentMasking: false },
}

const config: CodegenConfig = {
  schema: 'backend/api/schema.graphql',
  pluckConfig: {
    globalGqlIdentifierName: [],
    modules: [
      {
        name: '~/graphql/authoring',
        identifier: 'graphql',
      },
      {
        name: '~/graphql/monitor-authoring',
        identifier: 'graphql',
      },
      {
        name: '@groupher/frontend-core/graphql/authoring',
        identifier: 'graphql',
      },
    ],
  },
  generates: {
    'frontend/core/lib/graphql/generated/': {
      ...clientPreset,
      documents: sharedDocuments,
    },
    'frontend/core/lib/graphql/generated/monitor/': {
      ...clientPreset,
      documents: monitorDocuments,
    },
    'frontend/core/lib/graphql/generated/enums.ts': {
      plugins: ['typescript'],
      config: {
        onlyEnums: true,
        enumsAsConst: true,
      },
    },
  },
}

export default config
