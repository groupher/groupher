/**
 * Implements the Src Link Intent boundary inside Auth.
 *
 * Business position:
 *
 *   Browser / Gateway
 *     -> Auth module
 *     -> OAuth provider / Phoenix Accounts
 *     -> Session cookies or service token
 */

import { randomBytes } from 'node:crypto'

import type { TOauthProvider } from './oauth-providers'

export type TLinkIntent = {
  codeVerifier: string
  intentRef: string
  nonce: string
  provider: TOauthProvider
  returnTo: string
  browserSessionRef: string
}

const INTENT_REF_PATTERN = /^li_[A-Za-z0-9_-]{20,80}$/

const opaqueRef = (prefix: string): string => `${prefix}${randomBytes(24).toString('base64url')}`

/** Creates code verifier from typed auth inputs. */
export const createCodeVerifier = (): string => `cv_${randomBytes(32).toString('base64url')}`

/** Creates link intent from typed auth inputs. */
export const createLinkIntent = ({
  browserSessionRef,
  provider,
  returnTo,
}: {
  browserSessionRef: string
  provider: TOauthProvider
  returnTo: string
}): TLinkIntent => {
  return {
    browserSessionRef,
    codeVerifier: createCodeVerifier(),
    intentRef: opaqueRef('li_'),
    nonce: opaqueRef('ln_'),
    provider,
    returnTo,
  }
}

/** Reports whether valid intent ref at the auth boundary. */
export const isValidIntentRef = (value: string): boolean => INTENT_REF_PATTERN.test(value)

/** Runs the encode link state operation at the auth boundary. */
export const encodeLinkState = (intent: Pick<TLinkIntent, 'intentRef' | 'nonce'>): string =>
  `${intent.intentRef}.${intent.nonce}`

/** Runs the decode link state operation at the auth boundary. */
export const decodeLinkState = (value: string): { intentRef: string; nonce: string } | null => {
  const [intentRef, nonce, extra] = value.split('.')
  if (extra || !intentRef || !nonce || !isValidIntentRef(intentRef)) return null
  return { intentRef, nonce }
}
