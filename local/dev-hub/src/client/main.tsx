import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'

import { App } from './App'
import { ScenarioHistory } from './components/ScenarioHistory'
import { VerificationPanel } from './components/VerificationPanel'
import { ErrorBoundary } from './components/ErrorBoundary'

import './styles.css'

const root = document.getElementById('root')
if (!root) throw new Error('Dev Hub root element is missing.')

if ('__TAURI_INTERNALS__' in window) {
  document.documentElement.classList.add('desktop-shell')
}

createRoot(root).render(
  <StrictMode>
    <ErrorBoundary
      title='Dev Hub could not be displayed'
      message='Reload the local dashboard to reconnect to the managed services.'
      actionLabel='Reload Dev Hub'
      variant='page'
      onReset={() => window.location.reload()}
    >
      {location.pathname === '/verification' ? (
        <main className='app-shell scenario-history'>
          <p className='text-secondary-foreground mb-1 text-xs font-semibold tracking-widest'>
            GROUPHER DEV HUB
          </p>
          <h1 className='mb-5 text-2xl font-semibold'>验证观测</h1>
          <VerificationPanel />
        </main>
      ) : new URLSearchParams(location.search).get('view') === 'scenarios' ? (
        <ScenarioHistory />
      ) : (
        <App />
      )}
    </ErrorBoundary>
  </StrictMode>,
)
