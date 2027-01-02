import type { Page } from '@playwright/test'

import { visitSignedIn as signedIn } from '../fixtures/account-menu'
import { observe } from '../fixtures/observation'
import {
  preparePostList as prepare,
  publish as command,
  publishPost as post,
} from '../fixtures/publisher'

export { openAccountMenu } from '../fixtures/account-menu'

/** 记录完整页面导航，保留既有 load 等待语义。 */
export const visit = (page: Page, url: string) =>
  observe('browser.navigation', () => page.goto(url))

/** 记录真实页面刷新，包含原有权限和持久化读回。 */
export const refresh = (page: Page) => observe('browser.navigation', () => page.reload())

/** 记录登录壳层的导航和可交互验证。 */
export const visitSignedIn = (page: Page, url: string) =>
  observe('browser.signed-in-navigation', () => signedIn(page, url))

/** 单列帖子列表环境准备，避免计入发布耗时。 */
export const preparePostList = (...args: Parameters<typeof prepare>) =>
  observe('browser.post-list-prepare', () => prepare(...args))

/** 记录真实 Publisher 命令请求及其成功断言。 */
export const publish = (...args: Parameters<typeof command>) =>
  observe('browser.publisher-command', () => command(...args))

/** 记录文章首次发布请求。 */
export const publishPost = (...args: Parameters<typeof post>) =>
  observe('browser.publish-post', () => post(...args))
