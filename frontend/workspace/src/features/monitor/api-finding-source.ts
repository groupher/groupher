import type { ResultOf } from '@graphql-typed-document-node/core'
import { createElement } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'

import ApiEvidenceContext from './ApiEvidenceContext'
import { findingFilter, type TFindingSource } from './finding-source'
import {
  communityApiFinding,
  communityApiFindingEvidence,
  communityApiFindingGroups,
  pagedCommunityApiFindings,
  pagedPlatformApiFindings,
  platformApiFinding,
  platformApiFindingEvidence,
  platformApiFindingGroups,
} from './queries'

export type TApiEvidence = NonNullable<
  ResultOf<typeof communityApiFindingEvidence>['communityApiFindingEvidence']
>['entries'][number]

/** 按授权范围构造 API 问题、分组和检测快照证据的独立查询。 */
export function apiFindingSource(community?: string): TFindingSource<TApiEvidence> {
  return {
    key: community ? ['community', community, 'api'] : ['global', 'api'],
    groups: async (window, context) =>
      community
        ? (
            await browserGraphQLRequest(
              communityApiFindingGroups,
              { community, filter: findingFilter(window, false) },
              context,
            )
          ).communityApiFindingGroups
        : (
            await browserGraphQLRequest(
              platformApiFindingGroups,
              { filter: findingFilter(window, false) },
              context,
            )
          ).platformApiFindingGroups,
    findings: async (window, context, cursor) =>
      community
        ? (
            await browserGraphQLRequest(
              pagedCommunityApiFindings,
              { community, filter: findingFilter(window), cursor },
              context,
            )
          ).pagedCommunityApiFindings
        : (
            await browserGraphQLRequest(
              pagedPlatformApiFindings,
              { filter: findingFilter(window), cursor },
              context,
            )
          ).pagedPlatformApiFindings,
    finding: async (findingId, context) =>
      community
        ? (await browserGraphQLRequest(communityApiFinding, { community, findingId }, context))
            .communityApiFinding
        : (await browserGraphQLRequest(platformApiFinding, { findingId }, context))
            .platformApiFinding,
    evidence: async (findingId, snapshotToken, context, cursor) =>
      community
        ? (
            await browserGraphQLRequest(
              communityApiFindingEvidence,
              { community, findingId, snapshotToken, cursor },
              context,
            )
          ).communityApiFindingEvidence
        : (
            await browserGraphQLRequest(
              platformApiFindingEvidence,
              { findingId, snapshotToken, cursor },
              context,
            )
          ).platformApiFindingEvidence,
    evidenceIdentity: (entry) => `${entry.recordType}:${entry.recordId}`,
    evidenceTitle: (entry) => entry.requestId ?? entry.recordId,
    renderEvidenceContext: (entry) => createElement(ApiEvidenceContext, { entry }),
  }
}
