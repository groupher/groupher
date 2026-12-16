import { type SVGProps } from 'react'

function Groupher(props: SVGProps<SVGSVGElement>) {
  return (
    <svg width={'1em'} height={'1em'} viewBox={'-48 -48 608 608'} {...props}>
      <rect x={-48} y={-48} width={608} height={608} rx={152} fill={'black'} />
      <rect x={-26} y={-26} width={564} height={564} rx={130} fill={'white'} />
      <rect width={512} height={512} rx={104} fill={'#000'} />
      <g
        fill={'#fff'}
        transform={'translate(256 304) scale(2.3974358974358974) translate(-94 -62)'}
      >
        <g transform={'translate(16 12)'}>
          <path d={'M28 14Q28 0 42 0H138Q156 0 156 18V59Q156 76 139 76V42Q139 14 110 14Z'} />
          <path
            transform={'translate(0 24)'}
            fillRule={'evenodd'}
            d={
              'M18 0H110Q128 0 128 18V28a10 10 0 0 0 0 20V58Q128 76 110 76H18Q0 76 0 58V48a10 10 0 0 0 0 -20V18Q0 0 18 0ZM38 38a8 8 0 1 0 16 0a8 8 0 1 0 -16 0ZM71 38a11 5.5 0 1 0 22 0a11 5.5 0 1 0 -22 0Z'
            }
          />
        </g>
      </g>
    </svg>
  )
}

export default Groupher
