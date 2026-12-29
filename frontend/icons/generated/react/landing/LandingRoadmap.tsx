import { useId, type SVGProps } from 'react'

function LandingRoadmap(props: SVGProps<SVGSVGElement>) {
  const id = useId()
  return (
    <svg
      viewBox={'0 -1 112 90'}
      fill={'none'}
      strokeLinecap={'round'}
      strokeLinejoin={'round'}
      {...props}
    >
      <defs>
        <clipPath id={'' + id + '-0'}>
          <path
            d={
              'M6.5 13.5A3.5 3.5 0 0 1 10 10H34A3.5 3.5 0 0 1 37.5 13.5V18.5A3.5 3.5 0 0 0 41 22H68.5A3.5 3.5 0 0 0 72 18.5A3.5 3.5 0 0 1 75.5 15H95.5A3.5 3.5 0 0 1 99 18.5V57.5A3.5 3.5 0 0 1 95.5 61H75.5A3.5 3.5 0 0 1 72 57.5V54.5A3.5 3.5 0 0 0 68.5 51H41A3.5 3.5 0 0 0 37.5 54.5V73.5A3.5 3.5 0 0 1 34 77H10A3.5 3.5 0 0 1 6.5 73.5Z'
            }
          />
        </clipPath>
      </defs>
      <g transform={'translate(4 0) rotate(-12 52 43)'}>
        <path
          d={
            'M6.5 13.5A3.5 3.5 0 0 1 10 10H34A3.5 3.5 0 0 1 37.5 13.5V18.5A3.5 3.5 0 0 0 41 22H68.5A3.5 3.5 0 0 0 72 18.5A3.5 3.5 0 0 1 75.5 15H95.5A3.5 3.5 0 0 1 99 18.5V57.5A3.5 3.5 0 0 1 95.5 61H75.5A3.5 3.5 0 0 1 72 57.5V54.5A3.5 3.5 0 0 0 68.5 51H41A3.5 3.5 0 0 0 37.5 54.5V73.5A3.5 3.5 0 0 1 34 77H10A3.5 3.5 0 0 1 6.5 73.5Z'
          }
          fill={'var(--landing-sticker-board, #fff)'}
          stroke={'var(--landing-sticker-rim, #fff)'}
          strokeWidth={3}
          style={{ vectorEffect: 'non-scaling-stroke', paintOrder: 'stroke' }}
        />
        <path
          d={
            'M6.5 13.5A3.5 3.5 0 0 1 10 10H34A3.5 3.5 0 0 1 37.5 13.5V18.5A3.5 3.5 0 0 0 41 22H68.5A3.5 3.5 0 0 0 72 18.5A3.5 3.5 0 0 1 75.5 15H95.5A3.5 3.5 0 0 1 99 18.5V57.5A3.5 3.5 0 0 1 95.5 61H75.5A3.5 3.5 0 0 1 72 57.5V54.5A3.5 3.5 0 0 0 68.5 51H41A3.5 3.5 0 0 0 37.5 54.5V73.5A3.5 3.5 0 0 1 34 77H10A3.5 3.5 0 0 1 6.5 73.5Z'
          }
          stroke={'var(--landing-sticker-keyline, #383838)'}
          strokeWidth={2.8}
          clipPath={'url(#' + id + '-0)'}
        />
        <g fill={'#242322'} opacity={'.12'} transform={'translate(0 1.5)'}>
          <rect x={10.5} y={14} width={23} height={17} rx={4} />
          <rect x={10.5} y={35} width={23} height={17} rx={4} />
          <rect x={44.75} y={28} width={20} height={17} rx={4} />
          <rect x={76} y={19} width={19} height={17} rx={4} />
          <rect x={76} y={40} width={19} height={17} rx={4} />
        </g>
        <g fill={'var(--landing-sticker-task, #f1f0ee)'}>
          <rect x={10.5} y={14} width={23} height={17} rx={4} />
          <rect x={76} y={19} width={19} height={17} rx={4} />
          <rect x={76} y={40} width={19} height={17} rx={4} />
        </g>
        <g fill={'var(--landing-sticker-accent, var(--landing-sticker-default-accent, #8b60cf))'}>
          <rect x={10.5} y={35} width={23} height={17} rx={4} />
          <rect x={44.75} y={28} width={20} height={17} rx={4} />
        </g>
        <g stroke={'var(--landing-sticker-ink, #383838)'} strokeWidth={1.9}>
          <circle cx={22} cy={22.5} r={4.7} />
          <path d={'m17 66.5 3-4m4 4 3-4'} />
          <path d={'m81.5 27.5 2.6 2.6 5.4-5.4'} />
          <path d={'m82.5 45.5 6 6m0-6-6 6'} />
        </g>
        <g stroke={'#fff'} strokeWidth={1.9}>
          <circle cx={22} cy={43.5} r={4.7} />
          <circle cx={54.75} cy={36.5} r={4.7} />
        </g>
        <path d={'M54.75 31.8a4.7 4.7 0 0 1 0 9.4Z'} fill={'#fff'} />
      </g>
    </svg>
  )
}

export default LandingRoadmap
