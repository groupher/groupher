// Lobe Icons 1.107.0 · MIT · LobeIcons.LICENSE.txt
import { useId, type SVGProps } from 'react'

const SVG = (props: SVGProps<SVGSVGElement>) => {
  const uid = useId()
  return (
    <svg height='1em' viewBox='0 0 24 24' width='1em' xmlns='http://www.w3.org/2000/svg' {...props}>
      <title>Gemini CLI</title>
      <path
        d='M0 4.391A4.391 4.391 0 014.391 0h15.217A4.391 4.391 0 0124 4.391v15.217A4.391 4.391 0 0119.608 24H4.391A4.391 4.391 0 010 19.608V4.391z'
        fill={`url(#${uid}-0)`}
      ></path>
      <path
        clipRule='evenodd'
        d='M19.74 1.444a2.816 2.816 0 012.816 2.816v15.48a2.816 2.816 0 01-2.816 2.816H4.26a2.816 2.816 0 01-2.816-2.816V4.26A2.816 2.816 0 014.26 1.444h15.48zM7.236 8.564l7.752 3.728-7.752 3.727v2.802l9.557-4.596v-3.866L7.236 5.763v2.801z'
        fill='#1E1E2E'
        fillRule='evenodd'
      ></path>
      <defs>
        <linearGradient
          gradientUnits='userSpaceOnUse'
          id={`${uid}-0`}
          x1='24'
          x2='0'
          y1='6.587'
          y2='16.494'
        >
          <stop stopColor='#EE4D5D'></stop>
          <stop offset='.328' stopColor='#B381DD'></stop>
          <stop offset='.476' stopColor='#207CFE'></stop>
        </linearGradient>
      </defs>
    </svg>
  )
}

export default SVG
