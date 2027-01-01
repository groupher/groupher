import { renderHook } from '@testing-library/react'

import useDidMount from '~/hooks/useDidMount'
import useMount from '~/hooks/useMount'

it('marks the first mount, runs the effect once and cleans up on unmount', () => {
  const cleanup = vi.fn()
  const effect = vi.fn(() => cleanup)

  const values: boolean[] = []
  const { unmount } = renderHook(() => {
    values.push(useDidMount())
    useMount(effect)
  })

  expect.soft(values[0]).toBe(false)
  expect.soft(values.at(-1)).toBe(true)

  expect(effect).toHaveBeenCalledTimes(1)
  unmount()
  expect(cleanup).toHaveBeenCalledTimes(1)
})
