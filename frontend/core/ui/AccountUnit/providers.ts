import * as Logo from '@groupher/icons/logos'

import type { TOauthProvider } from '~/spec'

export const OAUTH_DISPLAY = {
  github: { name: 'GitHub', Icon: Logo.GitHub },
  linuxdo: { name: 'Linux DO', Icon: Logo.LinuxDo },
} satisfies Record<TOauthProvider, { name: string; Icon: typeof Logo.GitHub }>

/** Returns display metadata only for recognized OAuth providers. */
export const oauthDisplay = (provider: string) =>
  Object.prototype.hasOwnProperty.call(OAUTH_DISPLAY, provider)
    ? OAUTH_DISPLAY[provider as TOauthProvider]
    : undefined
