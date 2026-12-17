export const categoryLabel = {
  TICKET_SYNC: 'observer.categoryTicket',
  COMMAND_CONFIRMATION: 'observer.categoryCommand',
  MCP_INPUT: 'observer.categoryInput',
  MCP_AUTHORIZATION: 'observer.categoryAuthorization',
  OTHER: 'observer.categoryOther',
} as const

export const severityLabel = {
  HIGH: 'observer.severityHigh',
  WARNING: 'observer.severityWarning',
} as const

export const suggestionLabel = {
  TICKET_SYNC: 'observer.ticketSuggestion',
  COMMAND_CONFIRMATION: 'observer.commandSuggestion',
  MCP_INPUT: 'observer.mcpInputSuggestion',
  MCP_AUTHORIZATION: 'observer.mcpAuthSuggestion',
  OTHER: undefined,
} as const
