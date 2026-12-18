export const categoryLabel = {
  TICKET_SYNC: 'monitor.categoryTicket',
  COMMAND_CONFIRMATION: 'monitor.categoryCommand',
  MCP_INPUT: 'monitor.categoryInput',
  MCP_AUTHORIZATION: 'monitor.categoryAuthorization',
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
  OTHER: undefined,
} as const
