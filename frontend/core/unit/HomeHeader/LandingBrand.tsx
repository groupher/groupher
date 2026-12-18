import * as Logo from '@groupher/icons/logos'

import useTwBelt from '~/hooks/useTwBelt'

export default function LandingBrand() {
  const { cn, fg } = useTwBelt()

  return (
    <div className='row-center shrink-0 gap-3'>
      <Logo.Groupher aria-hidden='true' className='size-8' />
      <span className={cn('text-xl font-normal', fg('title'))}>Groupher</span>
    </div>
  )
}
