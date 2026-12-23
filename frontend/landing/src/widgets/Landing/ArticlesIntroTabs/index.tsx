import { motion, useReducedMotion, useTransform } from 'motion/react'
import { useState } from 'react'

import { THREAD } from '~/const/thread'
import type { TThread } from '~/spec'

import { usePickerCollapse } from '../../../stores/coverMotion/context'
import useSalon from '../salon/articles_intro_tabs'
import Content from './Content'
import Tabs from './Tabs'

export default function ArticlesIntroTabs() {
  const s = useSalon()
  const collapse = usePickerCollapse()
  const reducedMotion = useReducedMotion()
  const marginTop = useTransform(collapse, [0, 1], [56, -24])
  const [tab, setTab] = useState<TThread>(THREAD.POST)

  return (
    <motion.section
      style={{ marginTop: reducedMotion ? 56 : marginTop }}
      className={s.wrapper}
      data-landing-section='articles'
    >
      <Tabs tab={tab} onChange={(tab) => setTab(tab)} />
      <Content tab={tab} />
    </motion.section>
  )
}
