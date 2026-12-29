'use client'

import { lazy, Suspense, useEffect, useState, useSyncExternalStore } from 'react'

import {
  dismissLoginRequest,
  getLoginRequest,
  getServerLoginRequest,
  subscribeLoginRequest,
} from '~/auth/login-request'
const LoginPanel = lazy(() => import('~/ui/AccountUnit/Panel'))
const Registration = lazy(() => import('./Registration'))

export default function AuthLoginModal() {
  const request = useSyncExternalStore(
    subscribeLoginRequest,
    getLoginRequest,
    getServerLoginRequest,
  )

  const [registration, setRegistration] = useState(false)
  useEffect(() => {
    if (new URL(window.location.href).searchParams.get('oauthRegistration') === 'required') {
      setRegistration(true)
    }
  }, [])

  if (registration)
    return (
      <Suspense fallback={null}>
        <Registration
          onClose={() => {
            const url = new URL(window.location.href)
            url.searchParams.delete('oauthRegistration')
            window.history.replaceState(window.history.state, '', url)
            setRegistration(false)
          }}
        />
      </Suspense>
    )
  if (!request) return null

  return (
    <Suspense fallback={null}>
      <LoginPanel show returnTo={request.returnTo} onClose={dismissLoginRequest} />
    </Suspense>
  )
}
