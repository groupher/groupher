import * as Icon from '@groupher/icons/site'
import { AnimatePresence, domAnimation, LazyMotion, m, MotionConfig } from 'motion/react'
import type { ComponentType, FC, ReactNode, SVGProps } from 'react'

import useTrans from '~/hooks/useTrans'
import type { TSpace } from '~/spec'
import Button from '~/ui/Buttons/Button'

import useHelper from '../logic/useHelper'
import useWorkspaceEditGuard from '../SideMenu/useWorkspaceEditGuard'
import type { TDsbFieldKey } from '../spec.d'
import {
  SAVING_BAR_ANIMATION,
  SAVING_BAR_LAYOUT_TRANSITION,
  SAVING_BAR_TRANSITION,
} from './constant'
import useSalon, { cn } from './salon'

type TActionIcon = ComponentType<SVGProps<SVGSVGElement>>
type TSavingBarDensity = 'default' | 'compact'
type TSavingBarView = 'bottom' | 'inline'

type TProps = {
  field?: TDsbFieldKey | null
  prefix?: string
  hint?: ReactNode
  children?: ReactNode
  loading?: boolean
  isTouched?: boolean
  density?: TSavingBarDensity
  view?: TSavingBarView
  /** @deprecated Use density='compact' instead. */
  minimal?: boolean
  disabled?: boolean
  cancelText?: string
  saveText?: string
  cancelIcon?: TActionIcon | null
  saveIcon?: TActionIcon
  width?: string
  wrapperClassName?: string
  onCancel?: () => void
  onConfirm?: () => void
} & TSpace

const SavingBar: FC<TProps> = ({
  field = null,
  prefix = null,
  hint = null,
  children = null,
  isTouched = false,
  loading,
  density,
  view,
  minimal = false,
  disabled = false,
  cancelText,
  saveText,
  cancelIcon,
  saveIcon: SaveIcon = Icon.FloppyDisk,
  onCancel = console.log,
  onConfirm = console.log,
  width = 'w-full',
  wrapperClassName,
  ...spacing
}) => {
  const resolvedView = view ?? (children === null ? 'bottom' : 'inline')
  const resolvedDensity = density ?? (minimal ? 'compact' : 'default')
  const s = useSalon({ density: resolvedDensity, width, ...spacing })
  const { rollbackEdit, onSave, isPending } = useHelper()
  const { t } = useTrans()
  const resolvedPrefix = prefix ?? t('dsb.saving_bar.prefix')
  const resolvedCancelText = cancelText ?? t('dsb.saving_bar.cancel')
  const resolvedSaveText = saveText ?? t('dsb.saving_bar.save')
  const resolvedLoading = loading ?? isPending
  useWorkspaceEditGuard(isTouched, resolvedLoading && isTouched)
  const CancelIcon = cancelIcon === undefined && resolvedView === 'bottom' ? Icon.Back : cancelIcon
  const cancel = (): void => {
    onCancel?.()
    if (field) {
      rollbackEdit(field)
    }
  }
  const confirm = (): void => {
    if (field) {
      onSave(field)
      setTimeout(() => onConfirm?.(), 500)
    } else {
      onConfirm?.()
    }
  }
  const actions = (
    <div className={s.actions}>
      {!resolvedLoading && (
        <Button
          ghost
          noBorder
          size='small'
          className={s.cancelButton}
          ariaLabel={resolvedCancelText}
          onClick={cancel}
        >
          {CancelIcon && <CancelIcon className={s.cancelIcon} />}
          <span className={s.cancelLabel}>{resolvedCancelText}</span>
        </Button>
      )}
      <Button
        noBorder
        size='small'
        className={s.saveButton}
        disabled={disabled || resolvedLoading}
        loading={resolvedLoading}
        ariaLabel={resolvedSaveText}
        onClick={confirm}
      >
        <SaveIcon className={s.saveIcon} />
        <span className={s.saveLabel}>{resolvedSaveText}</span>
      </Button>
    </div>
  )

  if (children !== null) {
    if (isTouched) {
      return (
        <MotionConfig reducedMotion='user'>
          <LazyMotion features={domAnimation}>
            <m.div
              layout
              initial={SAVING_BAR_ANIMATION.initial}
              animate={SAVING_BAR_ANIMATION.animate}
              exit={SAVING_BAR_ANIMATION.exit}
              transition={SAVING_BAR_TRANSITION}
              className={s.container}
            >
              <div className={cn(s.wrapper, 'saving-bar-right-linear')}>
                {children}
                <div className='grow' />
                {actions}
              </div>
            </m.div>
          </LazyMotion>
        </MotionConfig>
      )
    }
    return children
  }

  return (
    <MotionConfig reducedMotion='user'>
      <LazyMotion features={domAnimation}>
        <AnimatePresence initial={false}>
          {isTouched && (
            <m.div
              key='saving-bar'
              layout
              initial={SAVING_BAR_ANIMATION.initial}
              animate={SAVING_BAR_ANIMATION.animate}
              exit={SAVING_BAR_ANIMATION.exit}
              transition={SAVING_BAR_LAYOUT_TRANSITION}
              className='overflow-hidden'
            >
              {/* Keep caller spacing/borders inside the measured height so they collapse smoothly. */}
              <div className={wrapperClassName}>
                <div className={s.container}>
                  <div className={cn(s.wrapper, 'pl-2.5', 'saving-bar-right-linear')}>
                    <div className={s.message}>
                      <Icon.FloppyDisk className={s.infoIcon} />
                      <div className={s.hintText}>
                        <span>{resolvedPrefix}</span>
                        {hint && <span className={s.hint}>{hint}</span>}
                      </div>
                    </div>
                    <div className='grow' />
                    {actions}
                  </div>
                </div>
              </div>
            </m.div>
          )}
        </AnimatePresence>
      </LazyMotion>
    </MotionConfig>
  )
}

export default SavingBar
