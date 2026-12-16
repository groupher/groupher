import { render, screen } from '@testing-library/react'
import { describe, expect, it } from 'vitest'

import HomeLogo from '.'

describe('HomeLogo', () => {
  it('renders without store providers', () => {
    render(<HomeLogo size={4} />)

    expect(screen.getByRole('img', { name: 'Groupher' })).toBeInTheDocument()
  })
})
