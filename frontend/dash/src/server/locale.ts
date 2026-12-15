import { createServerFn } from '@tanstack/react-start'

import { LOCALE } from '~/const/i18n'
import { loadLocaleFile } from '~/i18n'
import { mcpMessages } from '~/i18n/mcp-authorizations'
import { I18N_NS } from '~/i18n/namespaces'

export type TCommunityLocale = {
  locale: typeof LOCALE.EN | typeof LOCALE.ZH
  localeData: string
  routeOverride: boolean
}

export const loadLocale = createServerFn({ method: 'GET', strict: false })
  .validator((data: { lang?: string; routeOverride?: boolean }) => data)
  .handler(async ({ data }): Promise<TCommunityLocale> => {
    const locale = data.lang === LOCALE.ZH ? LOCALE.ZH : LOCALE.EN
    const localeData = await loadLocaleFile(locale, [...I18N_NS.DASHBOARD, ...I18N_NS.PASSPORT])

    return {
      locale,
      localeData: JSON.stringify({ ...localeData, ...mcpMessages[locale] }),
      routeOverride: Boolean(data.routeOverride),
    }
  })
