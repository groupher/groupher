import CircleSVG from '@groupher/icons/landing/CircleDuo'
import CloudSVG from '@groupher/icons/landing/CloudDuo'
import DiamandSVG from '@groupher/icons/landing/DiamandDuo'
import FingerSVG from '@groupher/icons/landing/FingerPrintDuo'
import EmojiSVG from '@groupher/icons/landing/HeartDuo'
import SearchSVG from '@groupher/icons/landing/SearchDuo'
import SqaureSrewSVG from '@groupher/icons/landing/SqaureSrewDuo'
import SquareSVG from '@groupher/icons/landing/SquareDuo'
import StarSVG from '@groupher/icons/landing/StarDuo'
import TriangleSVG from '@groupher/icons/landing/TriangleDuo'
import UserSVG from '@groupher/icons/landing/UserDuo'
import * as Icon from '@groupher/icons/site'
import { useReducedMotion } from 'motion/react'
import { includes, keys } from 'ramda'
import { type FC, useState } from 'react'

import useTrans from '~/hooks/useTrans'

import useInterval from '../../../../hooks/useInterval'
import useSalon, { cn } from '../../salon/battery_bento/grid_blocks'
import { SHINE_DOTS } from './constant'
import Slogan from './Slogan'

const GridBlocks: FC = () => {
  const shouldReduceMotion = useReducedMotion()
  const { t } = useTrans()
  const s = useSalon()
  const [shineIdx, setShineIdx] = useState(0)

  useInterval(
    () => {
      setShineIdx((current) => (current >= keys(SHINE_DOTS).length - 1 ? 0 : current + 1))
    },
    shouldReduceMotion ? null : 2000,
  )

  return (
    <div className={s.wrapper}>
      <Slogan />
      <div className={s.inner}>
        <div className={cn(s.rowLine, 'top-0')} />
        <div className={cn(s.line, 'left-80 ml-3')} />
        <div className={cn(s.line, 'right-80 mr-8')} />
        <div className={cn(s.rowLine, 'top-40 mt-3')} />

        <SquareSVG
          className={cn(
            s.vibeIcon,
            'left-80 ml-1 -mt-1.5',
            includes('1', SHINE_DOTS[shineIdx]) && s.vibeDown,
          )}
        />
        <CircleSVG
          className={cn(
            s.vibeIcon,
            'right-80 mr-6 -mt-1.5',
            includes('2', SHINE_DOTS[shineIdx]) && s.vibeDown,
          )}
        />
        <SqaureSrewSVG
          className={cn(
            s.vibeIcon,
            'left-80 top-40 ml-1 mt-1.5',
            includes('3', SHINE_DOTS[shineIdx]) && s.vibeDown,
          )}
        />

        <DiamandSVG
          className={cn(
            s.vibeIcon,
            'right-80 top-40 mr-6 mt-1.5',
            includes('4', SHINE_DOTS[shineIdx]) && s.vibeDown,
          )}
        />

        <TriangleSVG
          className={cn(
            s.vibeIcon,
            'left-80 -bottom-2 ml-1 mb-0.5',
            includes('5', SHINE_DOTS[shineIdx]) && s.vibeDown,
          )}
        />

        <StarSVG
          className={cn(
            s.vibeIcon,
            'right-80 -bottom-2 mr-6 mb-0.5',
            includes('5', SHINE_DOTS[shineIdx]) && s.vibeDown,
          )}
        />

        <div className={s.block}>
          <div className={s.iconBox}>
            <CloudSVG className={cn(s.blockIcon, s.fillPurple, 'opacity-65')} />
          </div>
          <h3 className={s.title}>{t('landing.battery.deployment.title')}</h3>
          <div className={s.desc}>{t('landing.battery.deployment.desc')}</div>
        </div>

        <div className={s.block}>
          <div className={s.iconBox}>
            <SearchSVG className={cn(s.blockIcon, s.fillBlue)} />
          </div>
          <h3 className={s.title}>{t('landing.battery.search.title')}</h3>
          <div className={s.desc}>{t('landing.battery.search.desc')}</div>
        </div>

        <div className={s.block}>
          <div className={s.iconBox}>
            <FingerSVG className={cn(s.blockIcon, s.fillGreen)} />
          </div>
          <h3 className={s.title}>{t('landing.battery.oauth.title')}</h3>
          <div className={s.desc}>{t('landing.battery.oauth.desc')}</div>
        </div>

        <div className={s.block}>
          <div className={s.iconBox}>
            <UserSVG className={cn(s.blockIcon, s.fillOrange)} />
          </div>
          <h3 className={s.title}>{t('landing.battery.notifications.title')}</h3>
          <div className={s.desc}>{t('landing.battery.notifications.desc')}</div>
        </div>

        <div className={s.block}>
          <div className={s.iconBox}>
            <EmojiSVG className={cn(s.blockIcon, s.fillRed)} />
          </div>
          <h3 className={s.title}>{t('landing.battery.reactions.title')}</h3>
          <div className={s.desc}>{t('landing.battery.reactions.desc')}</div>
        </div>

        <div className={s.block}>
          <div className={s.iconBox}>
            <Icon.BracketsCurly className={cn(s.blockIcon, s.fillCyan, 'opacity-60')} />
          </div>
          <h3 className={s.title}>{t('landing.battery.development.title')}</h3>
          <div className={s.desc}>{t('landing.battery.development.desc')}</div>
        </div>

        <div className={cn(s.rowLine, 'bottom-0')} />
      </div>
    </div>
  )
}

export default GridBlocks
