import { afterEach, describe, expect, it, vi } from 'vitest'

import {
  dismissLoginRequest,
  getLoginRequest,
  requestLogin,
  subscribeLoginRequest,
} from './login-request'

describe('login request store', () => {
  afterEach(() => dismissLoginRequest())

  it('retains the request and notifies mounted UI until unsubscribed', () => {
    const listener = vi.fn()
    const unsubscribe = subscribeLoginRequest(listener)
    requestLogin({ returnTo: '/home/doc/editor' })
    expect(getLoginRequest()).toEqual({ returnTo: '/home/doc/editor' })
    dismissLoginRequest()
    expect(getLoginRequest()).toBeNull()
    requestLogin()
    expect(listener).toHaveBeenCalledTimes(3)
    dismissLoginRequest()
    expect(listener).toHaveBeenCalledTimes(4)
    unsubscribe()
    requestLogin()
    expect(listener).toHaveBeenCalledTimes(4)
  })
})
