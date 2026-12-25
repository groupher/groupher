import useTrans from '~/hooks/useTrans'
import Tabs from '~/ui/Switcher/Tabs'

import useSalon from './salon/panel'

export default function RecordTabs({
  value,
  onChange,
}: {
  value: string
  onChange: (value: string) => void
}) {
  const s = useSalon()
  const { t } = useTrans()
  return (
    <div className={s.tabs}>
      <Tabs
        size='small'
        activeKey={value}
        bottomSpace={1.5}
        items={(['overview', 'raw', 'related'] as const).map((slug) => ({
          slug,
          label: t(`monitor.${slug}`),
        }))}
        onChange={onChange}
      />
    </div>
  )
}
