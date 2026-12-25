import { createFileRoute } from '@tanstack/react-router'

import useAccount from '~/stores/account/hooks'
import WidgetInstallation from '~/unit/DsbThread/Widgets'

export const Route = createFileRoute('/$community/widgets/')({
  component: WidgetsIndexPage,
})

function WidgetsIndexPage() {
  const { community } = Route.useParams()
  const { accountScope } = useAccount()
  return accountScope ? (
    <WidgetInstallation
      key={JSON.stringify([community, accountScope])}
      community={community}
      accountScope={accountScope}
      loaderUrl={process.env.NEXT_PUBLIC_WIDGET_LOADER_URL!}
    />
  ) : null
}
