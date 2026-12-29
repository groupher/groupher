import * as Logo from '@groupher/icons/logos'

import useSalon, { cn } from '../../salon/dashboard_intros/import_tab/content'

export default function Content() {
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={s.head}>
        <Logo.Groupher aria-hidden='true' className={s.logo} />
        <div className={s.title}>Groupher</div>
      </div>

      <div className={cn(s.bar, 'mt-3.5')} />
      <div className={cn(s.bar, 'w-28')} />
      <div className={cn(s.bar, 'w-32 opacity-15')} />
      <div className={cn(s.bar, 'w-20 opacity-10')} />
      <div className={cn(s.bar, 'opacity-5')} />
    </div>
  )
}
