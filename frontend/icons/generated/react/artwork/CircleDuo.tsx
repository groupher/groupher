import { type SVGProps } from 'react'

function CircleDuo(props: SVGProps<SVGSVGElement>) {
  return (
    <svg
      xmlns={'http://www.w3.org/2000/svg'}
      width={'32'}
      height={'32'}
      viewBox={'0 0 256 256'}
      {...props}
    >
      <path d={'M224 128a96 96 0 1 1-96-96 96 96 0 0 1 96 96Z'} fill={'white'} />
      <path
        d={
          'M128 24a104 104 0 1 0 104 104A104.11 104.11 0 0 0 128 24Zm0 192a88 88 0 1 1 88-88 88.1 88.1 0 0 1-88 88Z'
        }
      />
    </svg>
  )
}

export default CircleDuo
