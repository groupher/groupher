import * as Logo from '@groupher/icons/logos'

import Img from '~/Img'

import useSalon, { cn } from '../../salon/dashboard_intros/import_tab/header_card'

export default function HeaderCard() {
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={cn(s.imcard, 'rotate-3')}>
        <Logo.GitHub className={s.svgIcon} />
        <Img src='landing/products/gitlab.png' className={s.img} />
        <Logo.Notion className={s.svgIcon} />
        <Img src='landing/products/linear.png' className={s.img} />
        <Img src='landing/products/jira.png' className={cn(s.img, 'size-6')} />
      </div>
      <div className={cn(s.imcard, s.otherCard, '-rotate-2')}>
        <Logo.Markdown className={s.svgIcon} />
        <Img src='landing/products/cvs.png' className={cn(s.img, 'size-6')} />
      </div>
    </div>
  )
}
