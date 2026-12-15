import type { ReactNode, SVGProps } from 'react'

const dimensions = { xs: 12, sm: 14, md: 16, lg: 20, xl: 24, '2xl': 32 } as const

type Forbidden = 'width' | 'height' | 'weight' | 'provider'

export type TIconSize = keyof typeof dimensions
export type TIconProps = Omit<SVGProps<SVGSVGElement>, Forbidden | 'size'> & {
  [K in Forbidden]?: never
} & { size?: TIconSize }

function svgProps({ size, width, height, weight, provider, ...props }: TIconProps) {
  const requested = typeof size === 'string' ? dimensions[size] : undefined
  const dimension = typeof requested === 'number' ? requested : dimensions.md
  return { 'aria-hidden': true, ...props, width: dimension, height: dimension }
}

export function createGlyph(
  viewBox: string,
  attributes: SVGProps<SVGSVGElement>,
  geometry: ReactNode,
) {
  return function Icon(props: TIconProps) {
    return (
      <svg {...attributes} {...svgProps(props)} viewBox={viewBox}>
        {geometry}
      </svg>
    )
  }
}

/** Creates the common single-path Phosphor glyph using the shared SVG defaults. */
export function createPathGlyph(d: string) {
  const geometry = <path d={d} />
  return function Icon(props: TIconProps) {
    return (
      <svg fill='currentColor' {...svgProps(props)} viewBox='0 0 256 256'>
        {geometry}
      </svg>
    )
  }
}
