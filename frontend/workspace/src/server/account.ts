import type { ResultOf } from '@graphql-typed-document-node/core'

import type { sessionState } from '~/schemas/pages/user'
import type { TUser } from '~/spec'
import type { TInit as TAccountInit } from '~/stores/account/spec'

/** 从真实会话响应生成 Workspace 账号初始化状态。 */
export const accountFromSession = (
  session: ResultOf<typeof sessionState>['sessionState'] | undefined,
): TAccountInit => {
  const sessionUser = session?.isValid ? session.user : null
  const user: TUser | null = sessionUser
    ? (() => {
        const {
          subscribedCommunitiesCount: _subscribedCommunitiesCount,
          social,
          ...publicUser
        } = sessionUser

        return {
          ...publicUser,
          login: sessionUser.login ?? undefined,
          nickname: sessionUser.nickname ?? undefined,
          avatar: sessionUser.avatar ?? undefined,
          bio: sessionUser.bio ?? undefined,
          shortbio: sessionUser.shortbio ?? undefined,
          geoCity: sessionUser.geoCity ?? undefined,
          location: sessionUser.location ?? undefined,
          social: social
            ? {
                github: social.github ?? undefined,
                twitter: social.twitter ?? undefined,
                company: social.company ?? undefined,
                blog: social.blog ?? undefined,
              }
            : undefined,
        }
      })()
    : null

  return {
    loading: false,
    user,
  }
}
