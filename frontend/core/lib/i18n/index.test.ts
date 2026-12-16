import { describe, expect, it } from 'vitest'

import { LOCALE } from '~/const/i18n'
import METRIC from '~/const/metric'

import { getI18nNamespacesByMetric, loadLocaleFile } from './index'

describe('Dash 语言切换的权限标签', () => {
  it('客户端重新加载的命名空间包含 Passport，切换语言后日志权限标签仍存在', async () => {
    const namespaces = getI18nNamespacesByMetric(METRIC.DASHBOARD)
    expect(namespaces).toEqual(['base', 'dashboard', 'passport'])
    const en = await loadLocaleFile(LOCALE.EN, namespaces)
    const zh = await loadLocaleFile(LOCALE.ZH, namespaces)
    expect(en['passport.logger.read']).toBe('View community logs')
    expect(en['passport.logger.user.read']).toBe('Query community logs by user')
    expect(zh['passport.logger.read']).toBe('查看社区日志')
    expect(zh['passport.logger.user.read']).toBe('按用户查询社区日志')
  })
})
