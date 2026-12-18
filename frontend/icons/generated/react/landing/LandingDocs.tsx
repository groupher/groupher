import { useId, type SVGProps } from 'react'

function LandingDocs(props: SVGProps<SVGSVGElement>) {
  const id = useId()
  return (
    <svg
      viewBox={'0 -6 112 96'}
      fill={'none'}
      strokeLinecap={'round'}
      strokeLinejoin={'round'}
      {...props}
    >
      <defs>
        <clipPath id={'' + id + '-0'}>
          <path d={'M78 36h8q5 0 5 5v12q0 5-5 5h-8Z'} />
        </clipPath>
        <clipPath id={'' + id + '-1'}>
          <path d={'M34 7h35l15 15v49a7 7 0 0 1-7 7H34a7 7 0 0 1-7-7V14a7 7 0 0 1 7-7Z'} />
        </clipPath>
      </defs>
      <g transform={'rotate(14 56 43)'}>
        <path
          d={'M78 36h8q5 0 5 5v12q0 5-5 5h-8Z'}
          fill={'var(--landing-sticker-paper, #fff)'}
          stroke={'var(--landing-sticker-rim, #fff)'}
          strokeWidth={3}
          style={{ vectorEffect: 'non-scaling-stroke', paintOrder: 'stroke' }}
        />
        <path
          d={'M78 36h8q5 0 5 5v12q0 5-5 5h-8Z'}
          fill={'var(--landing-sticker-tab, #f8eacc)'}
          stroke={'var(--landing-sticker-keyline, #383838)'}
          strokeWidth={3}
          clipPath={'url(#' + id + '-0)'}
        />
        <path
          d={'M34 7h35l15 15v49a7 7 0 0 1-7 7H34a7 7 0 0 1-7-7V14a7 7 0 0 1 7-7Z'}
          fill={'var(--landing-sticker-paper, #fff)'}
          stroke={'var(--landing-sticker-rim, #fff)'}
          strokeWidth={3}
          style={{ vectorEffect: 'non-scaling-stroke', paintOrder: 'stroke' }}
        />
        <path
          d={'M34 7h35l15 15v49a7 7 0 0 1-7 7H34a7 7 0 0 1-7-7V14a7 7 0 0 1 7-7Z'}
          fill={'var(--landing-sticker-paper, #fff)'}
          stroke={'var(--landing-sticker-keyline, #383838)'}
          strokeWidth={3.2}
          clipPath={'url(#' + id + '-1)'}
        />
        <path d={'M69 7v15h15Z'} fill={'var(--landing-sticker-fold, #dad8dc)'} />
        <g fill={'var(--landing-sticker-rim, #383838)'}>
          <rect x={19} y={29} width={14} height={5} rx={2.5} />
          <rect x={19} y={60} width={14} height={5} rx={2.5} />
        </g>
        <path
          d={'M42 44h33l-2 7H41q-2-4 1-7Z'}
          fill={'var(--landing-sticker-highlight, #ffdf5f)'}
        />
        <path
          d={'M44 38h27M44 57h15'}
          stroke={'var(--landing-sticker-ink, #383838)'}
          strokeWidth={2}
        />
        <path d={'M44 47.5h25'} stroke={'#383838'} strokeWidth={2} />
      </g>
    </svg>
  )
}

export default LandingDocs
