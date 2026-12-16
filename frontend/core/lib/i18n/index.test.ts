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

  it('保留 Dashboard 初始语言和社区繁体中文覆盖中的 MCP 操作文案', async () => {
    const namespaces = getI18nNamespacesByMetric(METRIC.DASHBOARD)
    const en = await loadLocaleFile(LOCALE.EN, namespaces)
    const zhHant = await loadLocaleFile(LOCALE['ZH-HANT'], namespaces)

    expect(en['dsb.mcp.view']).toBe('Details')
    expect(zhHant['dsb.mcp.view']).toBe('查看详情')
    expect(zhHant['dsb.mcp.remove']).toBe('移除社区授权')
  })
})
