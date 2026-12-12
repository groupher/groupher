import { createFileRoute } from '@tanstack/react-router'

import Landing from '../widgets/Landing'

import dashboardStyles from '../widgets/Landing/DashboardIntros/styles.css?url'
import mcpStyles from '../widgets/Landing/McpDemo/styles.css?url'

export const Route = createFileRoute('/')({
  head: () => ({
    links: [
      { rel: 'stylesheet', href: dashboardStyles },
      { rel: 'stylesheet', href: mcpStyles },
    ],
  }),
  component: Landing,
})
