import { describe, expect, it } from 'vitest'

import { LOCALE } from '~/const/i18n'
import METRIC from '~/const/metric'

import { getI18nNamespacesByMetric, loadLocaleFile } from './index'

it.each([
  [LOCALE.EN, 'Dash', 'Settings'],
  [LOCALE.ZH, '设置', '账户设置'],
] as const)(
  'Workspace 的 Tab、封面和面包屑使用同一名称，账户设置独立 (%s)',
  async (locale, deck, account) => {
    const messages = await loadLocaleFile(locale, getI18nNamespacesByMetric(METRIC.WORKSPACE))
    expect(messages['dsb.workspace.settings']).toBe(deck)
    expect(messages['dsb.covers.settings.title']).toBe(deck)
    expect(messages['dsb.settings.title']).toBe(deck)
    expect(messages['account.menu.settings']).toBe(account)
  },
)

describe('Dash 语言切换的权限标签', () => {
  it('客户端重新加载的命名空间包含 Passport，切换语言后日志权限标签仍存在', async () => {
    const namespaces = getI18nNamespacesByMetric(METRIC.WORKSPACE)
    expect(namespaces).toEqual(['base', 'dashboard', 'passport'])
    const en = await loadLocaleFile(LOCALE.EN, namespaces)
    const zh = await loadLocaleFile(LOCALE.ZH, namespaces)
    expect(en['passport.logger.read']).toBe('View community logs')
    expect(en['passport.logger.user.read']).toBe('Query community logs by user')
    expect(zh['passport.logger.read']).toBe('查看社区日志')
    expect(zh['passport.logger.user.read']).toBe('按用户查询社区日志')
  })
})

it('复制控件文案只随 Community 和 Dash 加载，不进入 Landing 首屏', async () => {
  for (const locale of [LOCALE.EN, LOCALE.ZH]) {
    for (const metric of [METRIC.WORKSPACE, METRIC.COMMUNITY]) {
      const messages = await loadLocaleFile(locale, getI18nNamespacesByMetric(metric))
      expect(messages['ui.copy']).toBeTruthy()
      expect(messages['ui.copied']).toBeTruthy()
      expect(messages['ui.copyFailed']).toBeTruthy()
    }
    const landing = await loadLocaleFile(locale, getI18nNamespacesByMetric(METRIC.LANDING))
    expect(landing).not.toHaveProperty('ui.copy')
    expect(landing).not.toHaveProperty('ui.copied')
    expect(landing).not.toHaveProperty('ui.copyFailed')
  }
})
