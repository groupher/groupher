import { describe, expect, it } from 'vitest'

import { easeTextureIntensity, sampleTextureRgb } from './helper'

describe('Shared texture sampling', () => {
  const pixels = new Uint8ClampedArray([
    255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 12, 34, 56, 255,
  ])

  it.each([
    [0, 0, [255, 0, 0]],
    [0.9, 0.9, [255, 0, 0]],
    [1, 0, [0, 255, 0]],
    [0, 1, [0, 0, 255]],
    [1, 1, [12, 34, 56]],
    [-3, 9, [0, 0, 255]],
    [9, -3, [0, 255, 0]],
  ])('samples (%s, %s) without changing edge or rounding semantics', (x, y, expected) => {
    expect(sampleTextureRgb(pixels, 2, 2, x, y)).toEqual(expected)
  })

  it.each([
    [-10, 0],
    [0, 0],
    [25, 0.15625],
    [50, 0.5],
    [75, 0.84375],
    [100, 1],
    [110, 1],
  ])('preserves the texture intensity curve at %s', (intensity, expected) => {
    expect(easeTextureIntensity(intensity)).toBe(expected)
  })
})
