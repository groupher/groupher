import { includes } from 'ramda'
import { length, limit } from 'stringz'

import { ARTICLE_CAT, ARTICLE_STATUS } from '~/const/gtd'
import { THREAD } from '~/const/thread'
import type { TArticleCat, TArticleStatus, TTransKey } from '~/spec'

import { isString } from './validator'

/**
 * cut extra length of a string
 * 截取固定长度字符串，并添加省略号（...）
 * @param {*string} str 需要进行处理的字符串，可含汉字
 * @param {*number} len 需要显示多少个汉字，两个英文字母相当于一个汉字
 */
export const cutRest = (str: string, len = 20): string => {
  if (!str || !isString(str)) return '...'
  return len >= length(str) ? str : `${limit(str, len, '')}...`
}

/**
 * prettyNum with human format
 * @see @link https://stackoverflow.com/questions/9461621/how-to-format-a-number-as-2-5k-if-a-thousand-or-more-otherwise-900-in-javascrip
 * e.g:
 * console.log(prettyNum(1200)) // => 1.2k
 *
 * @param {number} num
 * @param {number} [digits=1]
 * @returns {string}
 */
export const prettyNum = (num: number, digits = 1): string => {
  const si = [
    { value: 1, symbol: '' },
    { value: 1e3, symbol: 'k' },
    { value: 1e6, symbol: 'M' },
    { value: 1e9, symbol: 'G' },
    { value: 1e12, symbol: 'T' },
    { value: 1e15, symbol: 'P' },
    { value: 1e18, symbol: 'E' },
  ]
  const rx = /\.0+$|(\.[0-9]*[1-9])0+$/
  let i
  for (i = si.length - 1; i > 0; i -= 1) {
    if (num >= si[i].value) {
      break
    }
  }
  if (num < 1000) {
    return (num / si[i].value).toFixed(digits).replace(rx, '$1') + si[i].symbol
  }
  return `${(num / si[i].value).toFixed(digits).replace(rx, '$1') + si[i].symbol}+`
}

const FILE_SIZE_UNITS = ['B', 'KB', 'MB', 'GB', 'TB'] as const

/** Format a byte count with the nearest binary size unit for compact UI labels. */
export const fmtFileSize = (sizeBytes: number): string => {
  let value = Number.isFinite(sizeBytes) ? Math.max(0, sizeBytes) : 0
  let unitIndex = 0

  while (value >= 1024 && unitIndex < FILE_SIZE_UNITS.length - 1) {
    value /= 1024
    unitIndex += 1
  }

  const formatted =
    unitIndex === 0 ? Math.round(value).toString() : Number(value.toFixed(1)).toString()
  return `${formatted} ${FILE_SIZE_UNITS[unitIndex]}`
}

/**
 *  title case a string
 */
export const titleCase = (str: string): string => {
  return str.replace(/\w\S*/g, (t) => {
    return t.charAt(0).toUpperCase() + t.substr(1).toLowerCase()
  })
}

/**
 * camelize a string
 * e.g: GREEN_APPLE -> greenApple
 */
export const camelize = (str: string): string => {
  if (!str) return ''

  const a = str.toLowerCase().replace(/[-_\s.]+(.)?/g, (_, c) => (c ? c.toUpperCase() : ''))
  return a.substring(0, 1).toLowerCase() + a.substring(1)
}

// birthday is a Date

type TCovert = 'titleCase' | 'upperCase' | null
const doCovert = (value: string, opt: TCovert): string => {
  switch (opt) {
    case 'titleCase': {
      return titleCase(value)
    }
    case 'upperCase': {
      return value.toUpperCase()
    }
    default: {
      return value
    }
  }
}

/**
 * mainly used for thread -> url convert
 *
 * e.g:
 * post -> posts
 */
export const plural = (value: string, opt: TCovert = null): string => {
  if (
    includes(value, [THREAD.ACCOUNT, THREAD.DOC, THREAD.KANBAN, THREAD.ABOUT, THREAD.DASHBOARD])
  ) {
    return doCovert(value, opt)
  }

  return doCovert(`${value}s`, opt)
}

/**
 *  make url pretty
 *  https://bobbyhadz.com -> bobbyhadz.com
 *  http://bobbyhadz.com -> bobbyhadz.com
 */
export const prettyURL = (url: string): string => {
  return url.replace(/^https?:\/\//, '')
}

/**
 * alias GTD DONE key
 * 如果是问题，显示已解决，如果是其他，显示已完成
 */
export const toGTDLabelKey = (value: string): TTransKey => value.toUpperCase() as TTransKey

/** Runs the alias gtddone status operation at the frontend shared boundary. */
export const aliasGTDDoneStatus = (cat: TArticleCat, status: TArticleStatus): TTransKey => {
  if (status !== ARTICLE_STATUS.DONE) return toGTDLabelKey(status)

  switch (cat) {
    case ARTICLE_CAT.BUG: {
      return toGTDLabelKey(ARTICLE_STATUS.FIXED)
    }
    case ARTICLE_CAT.QA: {
      return toGTDLabelKey(ARTICLE_STATUS.SOLVED)
    }

    default: {
      return toGTDLabelKey(ARTICLE_STATUS.DONE)
    }
  }
}

/**
 * convert hex color to global gauss blur if need
 */
export const blurRGB = (color, blur = 100) => {
  if (color === '') return '#fff'
  if (!blur || blur === 100) return color
  return `color-mix(in srgb, ${color} ${blur}%, transparent)`
}

// for relative time
// utils/formatRelativeTime.ts
type Unit = 'second' | 'minute' | 'hour' | 'day' | 'week' | 'month' | 'year'

const UNITS: readonly [Unit, number][] = [
  ['year', 1000 * 60 * 60 * 24 * 365],
  ['month', 1000 * 60 * 60 * 24 * 30],
  ['week', 1000 * 60 * 60 * 24 * 7],
  ['day', 1000 * 60 * 60 * 24],
  ['hour', 1000 * 60 * 60],
  ['minute', 1000 * 60],
  ['second', 1000],
]

/** Runs the fmt relative time operation at the frontend shared boundary. */
export const fmtRelativeTime = (from: string | Date, now: number, locale: string): string => {
  const fromTime = typeof from === 'string' ? new Date(from).getTime() : from.getTime()
  const diff = fromTime - now

  for (const [unit, ms] of UNITS) {
    const value = Math.trunc(diff / ms)
    if (Math.abs(value) >= 1) {
      return new Intl.RelativeTimeFormat(locale, { numeric: 'auto' }).format(value, unit)
    }
  }

  return new Intl.RelativeTimeFormat(locale).format(0, 'second')
}
