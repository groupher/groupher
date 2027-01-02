import { render, screen } from '@testing-library/react'
import type { ReactNode } from 'react'
import { describe, expect, it, vi } from 'vitest'

import SavingBar from '.'

vi.mock('~/hooks/useTrans', () => ({
  default: () => ({
    t: (key: string) =>
      ({
        'dsb.saving_bar.cancel': 'Cancel',
        'dsb.saving_bar.prefix': 'Save changes',
        'dsb.saving_bar.save': 'Save',
      })[key] || key,
  }),
}))

vi.mock('../logic/useHelper', () => ({
  default: () => ({ onSave: vi.fn(), rollbackEdit: vi.fn(), isPending: false }),
}))
vi.mock('@groupher/icons/site/Back', () => ({
  default: () => <span data-testid='revert-icon' />,
}))
vi.mock('@groupher/icons/site/FloppyDisk', () => ({
  default: () => <span data-testid='save-icon' />,
}))
vi.mock('~/ui/Buttons/Button', () => ({
  default: ({
    ariaLabel,
    children,
    disabled,
    loading,
    onClick,
  }: {
    ariaLabel?: string
    children: ReactNode
    disabled?: boolean
    loading?: boolean
    onClick?: () => void
  }) => (
    <button
      type='button'
      aria-label={ariaLabel}
      aria-busy={loading}
      disabled={disabled}
      onClick={onClick}
    >
      {children}
    </button>
  ),
}))
vi.mock('./salon', () => ({
  cn: (...values: unknown[]) => values.filter(Boolean).join(' '),
  default: () => new Proxy<Record<string, string>>({}, { get: (_, key) => String(key) }),
}))

describe('SavingBar views', () => {
  it('shows save loading state and hides cancel while saving', () => {
    render(<SavingBar isTouched loading />)

    expect(screen.getByRole('button', { name: 'Save' })).toHaveAttribute('aria-busy', 'true')
    expect(screen.queryByRole('button', { name: 'Cancel' })).not.toBeInTheDocument()
  })
})
