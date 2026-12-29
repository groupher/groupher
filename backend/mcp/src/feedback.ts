import { EncryptJWT, jwtDecrypt } from 'jose'
import { z } from 'zod'

import type { Consent } from './oauth.ts'
import { PUBLIC_TOOLS } from './public-contract.ts'

const referenceLifetimeSeconds = 24 * 60 * 60
const referenceType = 'groupher-mcp-feedback-v1'
const utf8 = new TextEncoder()
const callIdSchema = z.uuid()

export const FEEDBACK_CATEGORIES = ['missing_capability'] as const
export const feedbackIntent = z.enum(['view', 'compare', 'inspect'])
export type FeedbackIntent = z.infer<typeof feedbackIntent>

export const feedbackInput = z.strictObject({
  callRef: z
    .string()
    .min(1)
    .max(768)
    .describe('The optional callRef returned by the original tool'),
  category: z.enum(FEEDBACK_CATEGORIES),
})

export interface McpFeedbackPayload {
  call_id: string
  feedback_subject: string
  category: (typeof FEEDBACK_CATEGORIES)[number]
}

export type McpFeedbackResult =
  | 'accepted'
  | 'duplicate'
  | 'invalid_reference'
  | 'pending'
  | 'rate_limited'
  | 'unavailable'

export interface McpFeedbackOptions {
  issue(callId: string): Promise<{ reference: string; subject: string }>
  submit(input: z.infer<typeof feedbackInput>): Promise<McpFeedbackResult>
}

export function supportsFeedback(tool: string) {
  return PUBLIC_TOOLS.some(entry => entry.name === tool && entry.feedback)
}

export const feedbackDescription =
  ' When this tool returns a callRef and lacks a needed capability, you may report the gap once with send_feedback.'

export function createFeedbackReferences(seed: string, issuer: string) {
  let keys: Promise<[CryptoKey, CryptoKey]> | undefined

  function signingKeys() {
    keys ??= crypto.subtle
      .importKey('raw', utf8.encode(seed), 'HKDF', false, ['deriveKey'])
      .then((source) => {
        const params = { name: 'HKDF', hash: 'SHA-256', salt: utf8.encode(issuer) }
        return Promise.all([
          crypto.subtle.deriveKey(
            { ...params, info: utf8.encode(referenceType + ':subject') },
            source,
            { name: 'HMAC', hash: 'SHA-256' },
            false,
            ['sign'],
          ),
          crypto.subtle.deriveKey(
            { ...params, info: utf8.encode(referenceType + ':reference') },
            source,
            { name: 'AES-GCM', length: 256 },
            false,
            ['encrypt', 'decrypt'],
          ),
        ])
      })
    return keys
  }

  return function bindFeedback(
    consent: Consent,
    isActive: () => Promise<boolean>,
    deliver: (payload: McpFeedbackPayload) => Promise<McpFeedbackResult>,
  ): McpFeedbackOptions {
    let fingerprint: Promise<string> | undefined
    function subject() {
      fingerprint ??= signingKeys().then(async ([key]) => {
        const identity = [
          consent.userId,
          consent.credentialId,
          consent.clientId,
          consent.authorizationId,
        ]
        const digest = await crypto.subtle.sign('HMAC', key, utf8.encode(JSON.stringify(identity)))
        return Array.from(new Uint8Array(digest), (byte) =>
          byte.toString(16).padStart(2, '0'),
        ).join('')
      })
      return fingerprint
    }

    return {
      async issue(callId) {
        const [owner, [, key]] = await Promise.all([subject(), signingKeys()])
        const reference = await new EncryptJWT()
          .setProtectedHeader({ alg: 'dir', enc: 'A256GCM', typ: referenceType })
          .setIssuer(issuer)
          .setSubject(owner)
          .setJti(callId)
          .setExpirationTime(Math.floor(Date.now() / 1000) + referenceLifetimeSeconds)
          .encrypt(key)
        return { reference, subject: owner }
      },
      async submit({ callRef, category }) {
        let callId: string
        let owner: string
        try {
          const [, key] = await signingKeys()
          const { payload } = await jwtDecrypt(callRef, key, {
            issuer,
            typ: referenceType,
            keyManagementAlgorithms: ['dir'],
            contentEncryptionAlgorithms: ['A256GCM'],
            requiredClaims: ['sub', 'jti', 'exp'],
          })
          const checkedId = callIdSchema.safeParse(payload.jti)
          owner = await subject()
          if (!checkedId.success || payload.sub !== owner) return 'invalid_reference'
          callId = checkedId.data
        } catch {
          return 'invalid_reference'
        }

        try {
          if (!(await isActive())) return 'invalid_reference'
          return await deliver({ call_id: callId, feedback_subject: owner, category })
        } catch {
          return 'unavailable'
        }
      },
    }
  }
}
