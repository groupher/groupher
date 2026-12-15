'use client'

import ResetSVG from '@groupher/icons/site/ArrowCounterClockwise'
import ArrowSVG from '@groupher/icons/site/ArrowLeft'
import CalendarSVG from '@groupher/icons/site/Calendar'
import DabbleCheckSVG from '@groupher/icons/site/Check'
import SearchSVG from '@groupher/icons/site/MagnifyingGlass'
import { getLocalTimeZone, today } from '@internationalized/date'
import { AnimatePresence, domAnimation, LazyMotion, m, MotionConfig } from 'motion/react'
import {
  Button as AriaButton,
  CalendarCell,
  CalendarGrid,
  CalendarGridBody,
  CalendarGridHeader,
  CalendarHeaderCell,
  DateInput,
  DateRangePicker,
  DateSegment,
  Dialog,
  Group,
  Heading,
  Popover,
  RangeCalendar,
} from 'react-aria-components'

import { CONDITION_MODE } from '~/const/mode'
import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'
import Input from '~/ui/Input'
import ConditionSelector from '~/unit/ConditionSelector'

import useSalon, { cn } from './salon/filter_bar'
import type { TCmsTableToolbarProps } from './types'

const DEFAULT_DATE_RANGE = (() => {
  const start = today(getLocalTimeZone())

  return {
    start,
    end: start.add({ days: 7 }),
  }
})()

export default function CmsTableToolbar({
  batchActions = null,
  multiSelectEnabled,
  onResetAction = null,
  onToggleMultiSelectAction,
  search = null,
  selectedCount,
  withCategory = false,
  withDateRange = false,
  withReset = true,
  withStatus = false,
  withTags = false,
}: TCmsTableToolbarProps) {
  const s = useSalon()
  const { t } = useTrans()
  const showBatchActions = !!batchActions && multiSelectEnabled && selectedCount > 0

  return (
    <MotionConfig reducedMotion='user'>
      <LazyMotion features={domAnimation}>
        <m.div
          layout
          transition={{ layout: { duration: 0.22, ease: 'easeOut' } }}
          className={s.wrapper}
        >
          <div className={s.main}>
            <Button
              ariaLabel='Toggle multi-select'
              size='tiny'
              onClick={() => onToggleMultiSelectAction(!multiSelectEnabled)}
              iconOnly
              ghost={!multiSelectEnabled}
            >
              <DabbleCheckSVG className={cn(s.icon, multiSelectEnabled && s.checkActive)} />
            </Button>

            {search && (
              <div className={s.inputWrapper}>
                <SearchSVG className={cn(s.icon, 'absolute left-2 top-2')} />
                <Input
                  value={search.value}
                  placeholder={search.placeholder ?? t('dsb.cms.filter.search_placeholder')}
                  className={s.input}
                  onChange={(e) => search.onChangeAction(e.currentTarget.value)}
                />
              </div>
            )}

            {withCategory && <ConditionSelector mode={CONDITION_MODE.CAT} selected={false} />}
            {withStatus && <ConditionSelector mode={CONDITION_MODE.STATUS} selected={false} />}
            {withTags && <ConditionSelector mode={CONDITION_MODE.TAG} selected={false} />}

            {withDateRange && <CmsDateRangePicker label={t('dsb.cms.filter.date_range')} />}

            <div className={s.grow} />

            {withReset && (
              <Button size='small' ghost noBorder onClick={onResetAction ?? undefined}>
                <ResetSVG className={cn(s.icon, 'mr-1')} />
                {t('dsb.cms.filter.reset')}
              </Button>
            )}
          </div>

          <AnimatePresence initial={false}>
            {showBatchActions && batchActions && (
              <m.div
                key='cms-table-action-bar'
                layout
                initial={{ opacity: 0, y: -6 }}
                animate={{ opacity: 1, y: 0 }}
                exit={{ opacity: 0, y: -6 }}
                transition={{
                  layout: { duration: 0.22, ease: 'easeOut' },
                  opacity: { duration: 0.16, ease: 'easeOut' },
                  y: { duration: 0.18, ease: 'easeOut' },
                }}
                className={s.actionBarPanel}
              >
                <div className={s.actionBarWrapper}>
                  <div className={s.actionBarMain}>
                    <div className={s.actionBarNote}>
                      {t('dsb.cms.action.selected_prefix')}
                      <div className={s.actionBarFocus}>{selectedCount}</div>
                      {t('dsb.cms.action.selected_suffix')}
                    </div>

                    {(batchActions.withCategory ||
                      batchActions.withStatus ||
                      batchActions.withTags ||
                      batchActions.withDelete) && (
                      <div className={s.actionBarActionNotes}>
                        <div className={s.actionBarNote}>{t('dsb.cms.action.label')}</div>
                        {batchActions.withCategory && (
                          <div className={s.actionBarNote}>{t('dsb.cms.table.category')}</div>
                        )}
                        {batchActions.withStatus && (
                          <div className={s.actionBarNote}>{t('dsb.cms.table.status')}</div>
                        )}
                        {batchActions.withTags && (
                          <div className={s.actionBarNote}>{t('dsb.cms.table.tags')}</div>
                        )}
                        {batchActions.withDelete && (
                          <div className={s.actionBarDeleteNote}>{t('dsb.cms.action.delete')}</div>
                        )}
                      </div>
                    )}

                    <div className={s.grow} />
                    <Button size='small' ghost noBorder onClick={batchActions.onCancelAction}>
                      {t('dsb.cms.action.cancel')}
                    </Button>
                    <div className={s.actionBarSpacer} />
                    <Button size='small' space={2} onClick={batchActions.onConfirmAction}>
                      {t('dsb.cms.action.confirm')}
                    </Button>
                  </div>
                </div>
              </m.div>
            )}
          </AnimatePresence>
        </m.div>
      </LazyMotion>
    </MotionConfig>
  )
}

function CmsDateRangePicker({ label }: { label: string }) {
  const s = useSalon()

  return (
    <DateRangePicker
      aria-label={label}
      className={s.dateRangePicker}
      defaultValue={DEFAULT_DATE_RANGE}
    >
      <Group className={s.dateRangeGroup}>
        <DateInput slot='start' className={s.dateRangeInput}>
          {(segment) => (
            <DateSegment
              segment={segment}
              className={cn(
                s.dateRangeSegment,
                segment.type === 'literal' && s.dateRangeLiteral,
                segment.isPlaceholder && s.dateRangeSegmentPlaceholder,
              )}
            />
          )}
        </DateInput>

        <span className={s.dateRangeDash}>-</span>

        <DateInput slot='end' className={s.dateRangeInput}>
          {(segment) => (
            <DateSegment
              segment={segment}
              className={cn(
                s.dateRangeSegment,
                segment.type === 'literal' && s.dateRangeLiteral,
                segment.isPlaceholder && s.dateRangeSegmentPlaceholder,
              )}
            />
          )}
        </DateInput>

        <AriaButton aria-label={label} className={s.dateRangeTrigger}>
          <CalendarSVG className={s.dateRangeTriggerIcon} />
        </AriaButton>
      </Group>

      <Popover placement='bottom start' offset={8} className={s.dateRangePopover}>
        <Dialog className={s.dateRangeDialog}>
          <RangeCalendar visibleDuration={{ months: 1 }} className={s.dateRangeCalendar}>
            <header className={s.dateRangeCalendarHeader}>
              <AriaButton slot='previous' className={s.dateRangeCalendarNav}>
                <ArrowSVG className={cn(s.dateRangeCalendarNavIcon, s.dateRangeCalendarNavPrev)} />
              </AriaButton>

              <Heading className={s.dateRangeCalendarTitle} />

              <AriaButton slot='next' className={s.dateRangeCalendarNav}>
                <ArrowSVG className={cn(s.dateRangeCalendarNavIcon, s.dateRangeCalendarNavNext)} />
              </AriaButton>
            </header>

            <CalendarGrid className={s.dateRangeCalendarGrid}>
              <CalendarGridHeader>
                {(day) => (
                  <CalendarHeaderCell className={s.dateRangeCalendarWeekHeader}>
                    {day}
                  </CalendarHeaderCell>
                )}
              </CalendarGridHeader>

              <CalendarGridBody>
                {(date) => (
                  <CalendarCell
                    date={date}
                    className={({ isSelected, isSelectionStart, isSelectionEnd, isToday }) =>
                      cn(
                        s.dateRangeCalendarCell,
                        (isSelected || isSelectionStart || isSelectionEnd) &&
                          s.dateRangeCalendarCellActive,
                        !isSelected &&
                          !isSelectionStart &&
                          !isSelectionEnd &&
                          isToday &&
                          s.dateRangeCalendarCellToday,
                      )
                    }
                  />
                )}
              </CalendarGridBody>
            </CalendarGrid>
          </RangeCalendar>
        </Dialog>
      </Popover>
    </DateRangePicker>
  )
}
