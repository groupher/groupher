import { useId } from 'react'

type TProps = {
  colors: readonly [string, string, string]
  seed: number
}

export default function CommunityBackdrop({ colors, seed }: TProps) {
  const id = useId()
  const [base, accent, edge] = colors

  return (
    <svg
      className='s-full absolute inset-0'
      viewBox='0 0 440 200'
      preserveAspectRatio='none'
      aria-hidden='true'
    >
      <defs>
        <filter id={id} colorInterpolationFilters='sRGB'>
          <feTurbulence
            type='fractalNoise'
            baseFrequency='0.32 0.58'
            numOctaves='3'
            seed={seed}
            result='paper'
          />
          <feDisplacementMap
            in='SourceGraphic'
            in2='paper'
            scale='10'
            xChannelSelector='R'
            yChannelSelector='G'
            result='paint'
          />
          <feColorMatrix
            in='paper'
            result='grain'
            values='0 0 0 0 0  0 0 0 0 0  0 0 0 0 0  1.1 0 0 0 0.21'
          />
          <feComposite in='paint' in2='grain' operator='in' />
        </filter>
      </defs>
      <g filter={`url(#${id})`} transform={seed % 2 ? 'translate(440 0) scale(-1 1)' : undefined}>
        <path
          fill={base}
          d='M30 115C10 96 68 101 50 79S8 40 53 54C91 66 99 79 140 60S194 23 234 39S288 62 327 33C359 9 387 18 364 51S383 67 405 60C443 48 405 92 385 104C356 124 426 127 398 145S343 132 296 151S229 184 189 160S113 172 81 173C43 174 100 132 61 126Z'
        />
        <path
          fill={accent}
          opacity='.9'
          d='M85 136Q145 85 201 94T323 82Q352 69 330 99Q314 116 378 108Q403 109 355 129T276 153Q231 188 186 158T73 165Z'
        />
        <path
          fill={edge}
          d='M28 138Q71 110 100 111T161 92Q185 84 166 105L123 133Q144 128 133 140L68 164L79 149Q13 165 28 138M278 56Q319 34 339 38L329 47L349 45Q333 66 276 69Z'
        />
        <path
          fill={base}
          d='M18 78q-14-18 5-12t10 15ZM119 42q-19-24 2-17t5 21ZM411 115q17-18 19-5t-19 5ZM300 171q24-12 14 2t-14-2Z'
        />
      </g>
    </svg>
  )
}
