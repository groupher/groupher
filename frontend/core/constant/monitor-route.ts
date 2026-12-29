// Monitor 路由独立于全局导航常量，非 Dashboard 宿主无需加载。
export const DSB_MONITOR_ROUTE = {
  OVERVIEW: 'monitoring',
  LOGS: 'monitoring/logs',
  MCP: 'monitoring/mcp',
  API: 'monitoring/api',
} as const
