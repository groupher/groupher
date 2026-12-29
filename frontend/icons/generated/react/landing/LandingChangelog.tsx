import { useId, type SVGProps } from 'react'

function LandingChangelog(props: SVGProps<SVGSVGElement>) {
  const id = useId()
  return (
    <svg
      viewBox={'0 -4 112 90'}
      fill={'none'}
      strokeLinecap={'round'}
      strokeLinejoin={'round'}
      {...props}
    >
      <defs>
        <clipPath id={'' + id + '-0'}>
          <path d={'M20 35q23-4 48-24l11 43Q53 50 23 59C9 61 6 37 20 35Z'} />
        </clipPath>
      </defs>
      <g transform={'rotate(-12 56 43)'}>
        <path
          d={'m31 51 1 18q1 7 7 7 5 0 6-6l1-19Z'}
          fill={'var(--landing-sticker-accent, var(--landing-sticker-default-accent, #8b60cf))'}
          stroke={'var(--landing-sticker-rim, #fff)'}
          strokeWidth={3}
          style={{ vectorEffect: 'non-scaling-stroke', paintOrder: 'stroke' }}
        />
        <ellipse
          cx={73}
          cy={32}
          rx={7}
          ry={22}
          fill={'var(--landing-sticker-rim, #fff)'}
          stroke={'var(--landing-sticker-rim, #fff)'}
          strokeWidth={3}
          style={{ vectorEffect: 'non-scaling-stroke', paintOrder: 'stroke' }}
          transform={'rotate(-14 73 32)'}
        />
        <path
          d={'M20 35q23-4 48-24l11 43Q53 50 23 59C9 61 6 37 20 35Z'}
          fill={'var(--landing-sticker-paper, #fff)'}
          stroke={'var(--landing-sticker-rim, #fff)'}
          strokeWidth={3}
          style={{ vectorEffect: 'non-scaling-stroke', paintOrder: 'stroke' }}
        />
        <path
          d={'M20 35q23-4 48-24l11 43Q53 50 23 59C9 61 6 37 20 35Z'}
          fill={'var(--landing-sticker-paper, #fff)'}
          stroke={'var(--landing-sticker-keyline, #383838)'}
          strokeWidth={3.4}
          clipPath={'url(#' + id + '-0)'}
        />
        <path
          d={'M31 32q-4 13 3 24'}
          stroke={'var(--landing-sticker-line, #383838)'}
          strokeWidth={1.5}
        />
        <path
          d={'m32 57 1 13q1 6 6 6 5 0 6-6l1-16Z'}
          fill={'var(--landing-sticker-accent, var(--landing-sticker-default-accent, #8b60cf))'}
        />
        <ellipse
          cx={73}
          cy={32}
          rx={7}
          ry={22}
          fill={'var(--landing-sticker-accent, var(--landing-sticker-default-accent, #8b60cf))'}
          transform={'rotate(-14 73 32)'}
        />
        <path
          d={'m85 19 9-7m-6 15 14-2m-12 11 10 2'}
          stroke={'var(--landing-sticker-rim, #383838)'}
          strokeWidth={2.6}
        />
      </g>
    </svg>
  )
}

export default LandingChangelog
