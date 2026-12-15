import type { ReactNode, SVGProps } from 'react'

const dimensions = { xs: 12, sm: 14, md: 16, lg: 20, xl: 24, '2xl': 32 } as const

type Forbidden = 'width' | 'height' | 'weight' | 'provider'

export type TIconSize = keyof typeof dimensions
export type TIconProps = Omit<SVGProps<SVGSVGElement>, Forbidden | 'size'> & {
  [K in Forbidden]?: never
} & { size?: TIconSize }

export function createGlyph(
  viewBox: string,
  attributes: SVGProps<SVGSVGElement>,
  draw: () => ReactNode,
) {
  return function Icon({ size, width, height, weight, provider, ...props }: TIconProps) {
    const dimension =
      typeof size === 'string' && Object.hasOwn(dimensions, size) ? dimensions[size] : dimensions.md

    return (
      <svg
        aria-hidden='true'
        {...attributes}
        {...props}
        viewBox={viewBox}
        width={dimension}
        height={dimension}
      >
        {draw()}
      </svg>
    )
  }
}

/** Creates the common single-path Phosphor glyph using the shared SVG defaults. */
export function createPathGlyph(d: string) {
  return createGlyph('0 0 256 256', pathAttributes, () => <path d={d} />)
}

const pathAttributes = { fill: 'currentColor' }
