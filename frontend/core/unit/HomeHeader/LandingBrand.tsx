import * as Logo from '@groupher/icons/logos'

import useTwBelt from '~/hooks/useTwBelt'

export default function LandingBrand() {
  const { cn, fg } = useTwBelt()

  return (
    <div className='row-center'>
      <Logo.Groupher aria-hidden='true' className='mr-1 size-5' />
      <h1 className={cn('bold-sm max-w-[80px] grow text-base', fg('digest'))}>Groupher</h1>
    </div>
  )
}
