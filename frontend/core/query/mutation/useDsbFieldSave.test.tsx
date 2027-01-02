import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { act, renderHook } from '@testing-library/react'
import type { ReactNode } from 'react'

import { FIELDS } from '~/constant/dsb-fields'
import type { TDsb } from '~/spec'
import { useDsbShellStore } from '~/stores/dsbShell/hooks'
import DsbShellProvider from '~/stores/dsbShell/provider'
import { FIELD } from '~/unit/DsbThread/constant'

import useDsbFieldSave from './useDsbFieldSave'

const mocks = vi.hoisted(() => ({ save: vi.fn() }))

vi.mock('~/query/mutation/useDsbSaveRunner', () => ({
  default: () => ({ save: mocks.save, isPending: false, error: null }),
}))
vi.mock('~/stores/community/hooks', () => ({ default: () => ({ slug: 'home' }) }))
vi.mock('~/hooks/useDsbTab', () => ({ default: () => ({ subTab: null }) }))

describe('useDsbFieldSave FAQ completion', () => {
  beforeEach(() => mocks.save.mockReset())

  const renderEditor = () => {
    const client = new QueryClient()
    const initialData = { ...FIELDS } as TDsb
    const wrapper = ({ children }: { children: ReactNode }) => (
      <QueryClientProvider client={client}>
        <DsbShellProvider community='home' demoMode={false} initialData={initialData}>
          {children}
        </DsbShellProvider>
      </QueryClientProvider>
    )

    return renderHook(() => ({ ...useDsbFieldSave(), store: useDsbShellStore() }), { wrapper })
  }

  it('clears the confirmed FAQ zone but preserves a newer zone on late completion', () => {
    const { result } = renderEditor()
    const submitTitle = () => {
      act(() => {
        result.current.store.setDocFaqSaveZone({ type: 'title' })
        result.current.mutation(FIELD.DOC_FAQ)
      })
      return mocks.save.mock.lastCall![0].afterConfirmed as (data: unknown) => void
    }

    const confirmed = submitTitle()
    act(() => confirmed(null))
    expect(result.current.store.docFaqSaveZone).toBeNull()

    const late = submitTitle()
    act(() => result.current.store.setDocFaqSaveZone({ type: 'desc' }))
    act(() => late(null))
    expect(result.current.store.docFaqSaveZone).toEqual({ type: 'desc' })
  })
})
