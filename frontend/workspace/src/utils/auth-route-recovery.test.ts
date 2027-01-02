import { beforeEach, describe, expect, it } from 'vitest'

import {
  authRouteRecoveryKey,
  clearAuthRouteRecoveryAttempt,
  hasAuthRouteRecoveryAttempt,
  markAuthRouteRecoveryAttempt,
} from './auth-route-recovery'

describe('auth route recovery guard', () => {
  beforeEach(() => sessionStorage.clear())

  it('isolates the recovery marker by URL until a successful route load', () => {
    const href = 'http://ws.groupher.localhost/home/overview'

    expect(hasAuthRouteRecoveryAttempt(href)).toBe(false)

    markAuthRouteRecoveryAttempt(href)

    expect(hasAuthRouteRecoveryAttempt(href)).toBe(true)
    expect(hasAuthRouteRecoveryAttempt('http://ws.groupher.localhost/home/post')).toBe(false)
    expect(sessionStorage.getItem(authRouteRecoveryKey(href))).toBe('attempted')

    clearAuthRouteRecoveryAttempt(href)

    expect(hasAuthRouteRecoveryAttempt(href)).toBe(false)
  })
})
