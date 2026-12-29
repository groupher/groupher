import { createFileRoute } from '@tanstack/react-router'

import { LOCALE } from '~/const/i18n'
import { mcpMessages } from '~/i18n/mcp-authorizations'
import useAccount from '~/stores/account/hooks'
import { ExtraLocaleContext, useExtraLocaleContext } from '~/stores/locale/extra-context'
import useLocale from '~/stores/locale/hooks'
import McpTokens from '~/unit/DsbThread/ThirdPart/Mcp'

export const Route = createFileRoute('/$community/third-part/mcp-authorizations')({
  component: McpPage,
})

function McpPage() {
  const { community } = Route.useParams()
  const { accountScope } = useAccount()
  const { locale } = useLocale()
  const parentMessages = useExtraLocaleContext()
  const messages =
    locale === LOCALE.ZH || locale === LOCALE['ZH-HANT'] ? mcpMessages.zh : mcpMessages.en
  return accountScope ? (
    <ExtraLocaleContext.Provider value={{ ...parentMessages, ...messages }}>
      <McpTokens
        key={JSON.stringify([community, accountScope])}
        community={community}
        accountScope={accountScope}
      />
    </ExtraLocaleContext.Provider>
  ) : null
}
