export const GROUPHER_USER_AUTHORIZATION_HEADER = 'X-Groupher-User-Authorization'
export const GROUPHER_COMMUNITY_SLUG_HEADER = 'X-Groupher-Community-Slug'
/** Browser intent owner assertion, verified against the authenticated Phoenix user. */
export const GROUPHER_EXPECTED_ACCOUNT_HEADER = 'x-groupher-expected-account'
/** A command was blocked before execution because its account no longer matches. */
export const COMMAND_ACCOUNT_MISMATCH = 'command_account_mismatch'
