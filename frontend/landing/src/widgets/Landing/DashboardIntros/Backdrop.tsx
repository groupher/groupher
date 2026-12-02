import useSalon from '../salon/dashboard_intros/backdrop'
import { SECTIONS } from './constant'
import type { TIntroSection } from './spec'

export default function Backdrop({ active }: { active: TIntroSection }) {
  const s = useSalon()
  return (
    <div aria-hidden='true' className={s.wrapper}>
      {SECTIONS.map((id) => (
        <div key={id} className={s.layer(id, id === active)} />
      ))}
    </div>
  )
}
