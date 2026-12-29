export const categoryLabel = {
  TICKET_SYNC: 'monitor.categoryTicket',
  COMMAND_CONFIRMATION: 'monitor.categoryCommand',
  MCP_INPUT: 'monitor.categoryInput',
  MCP_AUTHORIZATION: 'monitor.categoryAuthorization',
  API_SERVER: 'monitor.categoryApiServer',
  API_EXECUTION: 'monitor.categoryApiExecution',
  API_AUTHORIZATION: 'monitor.categoryApiAuthorization',
  API_PERFORMANCE: 'monitor.categoryApiPerformance',
  OTHER: 'monitor.categoryOther',
} as const

export const severityLabel = {
  HIGH: 'monitor.severityHigh',
  WARNING: 'monitor.severityWarning',
} as const

export const suggestionLabel = {
  TICKET_SYNC: 'monitor.ticketSuggestion',
  COMMAND_CONFIRMATION: 'monitor.commandSuggestion',
  MCP_INPUT: 'monitor.mcpInputSuggestion',
  MCP_AUTHORIZATION: 'monitor.mcpAuthSuggestion',
  API_SERVER: 'monitor.apiServerSuggestion',
  API_EXECUTION: 'monitor.apiExecutionSuggestion',
  API_AUTHORIZATION: 'monitor.apiAuthorizationSuggestion',
  API_PERFORMANCE: 'monitor.apiPerformanceSuggestion',
  OTHER: undefined,
} as const
