import { useId, type SVGProps } from 'react'

function LandingForum(props: SVGProps<SVGSVGElement>) {
  const id = useId()
  return (
    <svg viewBox={'0 0 112 86'} fill={'none'} {...props}>
      <defs>
        <clipPath id={'' + id + '-0'}>
          <rect x={8} y={29} width={83} height={45} rx={8} />
        </clipPath>
      </defs>
      <g transform={'rotate(8 56 43)'}>
        <path
          fill={'var(--landing-sticker-accent, var(--landing-sticker-default-accent, #8b60cf))'}
          stroke={'var(--landing-sticker-rim, #fff)'}
          strokeWidth={3}
          style={{ vectorEffect: 'non-scaling-stroke', paintOrder: 'stroke' }}
          strokeLinejoin={'round'}
          d={'M40 17h41a23 23 0 0 1 18 37q0 7 7 11-9 2-16-4a23 23 0 0 1-9 2H40a23 23 0 0 1 0-46Z'}
        />
        <rect
          x={8}
          y={29}
          width={83}
          height={45}
          rx={8}
          fill={'var(--landing-sticker-forum-card, #fff)'}
          stroke={'var(--landing-sticker-rim, #fff)'}
          strokeWidth={3}
          style={{ vectorEffect: 'non-scaling-stroke', paintOrder: 'stroke' }}
        />
        <rect
          x={8}
          y={29}
          width={83}
          height={45}
          rx={8}
          stroke={'var(--landing-sticker-keyline, #393939)'}
          strokeWidth={2.8}
          clipPath={'url(#' + id + '-0)'}
        />
        <g
          stroke={'var(--landing-sticker-ink, #141414)'}
          strokeWidth={2.5}
          strokeLinecap={'round'}
          strokeLinejoin={'round'}
        >
          <path d={'M26 57V46q0-5 5-4m-7 7h6'} />
          <circle cx={39} cy={53} r={4.1} />
          <path
            d={
              'M48 57v-8m0 3q2-4 6-3m4 0v5a3 3 0 0 0 6 0v-5m0 5v3m5 0v-8m0 3q0-4 3.5-3t3.5 3v5m0-5q0-4 3.5-3t3.5 3v5'
            }
            transform={'translate(-2)'}
          />
        </g>
      </g>
    </svg>
  )
}

export default LandingForum
