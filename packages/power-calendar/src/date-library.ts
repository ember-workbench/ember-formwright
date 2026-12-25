import { isNumber, isString } from '@sindresorhus/is'
import { localDay } from './dates.ts'
import { getDefaultLocale, registerDateLibrary, type DateLibrary } from 'ember-power-calendar/utils'

/*
 * ember-power-calendar delegates date math to a registered "date library" (its moment and
 * luxon packages are two). This one uses the platform's `Date` and `Intl`, so the controls
 * need no date package. An app that registered its own library keeps it.
 */

const DAY_MS = 86_400_000

/** The locale set by `withLocale` while power-calendar renders; the default otherwise. */
let currentLocale: string | null = null

function locale(): string {
  return currentLocale ?? defaultLocale()
}

function defaultLocale(): string {
  return new Intl.DateTimeFormat().resolvedOptions().locale
}

function unitOf(unit: string): string {
  return unit.replace(/s$/, '')
}

/** Clamps to the target month's last day, as moment and luxon do (Jan 31 + 1 month = Feb 28). */
function addMonths(date: Date, quantity: number): Date {
  const d = new Date(date)
  const day = d.getDate()
  d.setDate(1)
  d.setMonth(d.getMonth() + quantity)
  d.setDate(Math.min(day, localDay(d.getFullYear(), d.getMonth() + 1, 0).getDate()))
  return d
}

function addDays(date: Date, quantity: number): Date {
  const d = new Date(date)
  d.setDate(d.getDate() + quantity)
  return d
}

/** Any other unit is a number of milliseconds. */
function addTime(date: Date, quantity: number, unit: string): Date {
  const d = new Date(date)
  switch (unit) {
    case 'hour':
      d.setHours(d.getHours() + quantity)
      break
    case 'minute':
      d.setMinutes(d.getMinutes() + quantity)
      break
    case 'second':
      d.setTime(d.getTime() + 1000 * quantity)
      break
    default:
      d.setTime(d.getTime() + quantity)
  }
  return d
}

function add(date: Date, quantity: number, unit: string): Date {
  const u = unitOf(unit)
  switch (u) {
    case 'year':
      return addMonths(date, 12 * quantity)
    case 'month':
      return addMonths(date, quantity)
    case 'week':
      return addDays(date, 7 * quantity)
    case 'day':
      return addDays(date, quantity)
    default:
      return addTime(date, quantity, u)
  }
}

function startOf(date: Date, unit: string): Date {
  switch (unitOf(unit)) {
    case 'year':
      return localDay(date.getFullYear(), 0, 1)
    case 'month':
      return localDay(date.getFullYear(), date.getMonth(), 1)
    case 'week':
      return startOfWeek(startOf(date, 'day'), localeStartOfWeek(locale()))
    default:
      return localDay(date.getFullYear(), date.getMonth(), date.getDate())
  }
}

function endOfDay(date: Date): Date {
  const d = new Date(date)
  d.setHours(23, 59, 59, 999)
  return d
}

function endOf(date: Date, unit: string): Date {
  switch (unitOf(unit)) {
    case 'year':
      return endOfDay(localDay(date.getFullYear(), 11, 31))
    case 'month':
      return endOfDay(localDay(date.getFullYear(), date.getMonth() + 1, 0))
    case 'week':
      return endOfDay(endOfWeek(date, localeStartOfWeek(locale())))
    default:
      return endOfDay(date)
  }
}

/** 1 (Monday) to 7 (Sunday). */
function isoWeekday(date: Date): number {
  return date.getDay() || 7
}

function isSame(a: Date, b: Date, unit: string): boolean {
  // power-calendar also compares days with `@disabledDates` entries such as 'Sat'.
  if (!(a instanceof Date) || !(b instanceof Date)) return false
  const u = unitOf(unit)
  if (u === 'week') return +startOf(a, 'week') === +startOf(b, 'week')
  if (a.getFullYear() !== b.getFullYear()) return false
  if (u === 'year') return true
  if (a.getMonth() !== b.getMonth()) return false
  if (u === 'month') return true
  return a.getDate() === b.getDate()
}

/** Weekday names from Sunday, as power-calendar expects. */
function weekdays(format: 'long' | 'short' | 'narrow'): string[] {
  const formatter = new Intl.DateTimeFormat(locale(), { weekday: format })
  // 2023-01-01 was a Sunday.
  return Array.from({ length: 7 }, (_, i) => formatter.format(new Date(2023, 0, 1 + i)))
}

const TOKENS = /YYYY|MMMM|MMM|MM|M|DD|D|dddd|ddd/g

const pad = (n: number) => String(n).padStart(2, '0')

function part(date: Date, locale_: string, options: Intl.DateTimeFormatOptions): string {
  return new Intl.DateTimeFormat(locale_, options).format(date)
}

/** The text of each token that `TOKENS` finds. */
const TOKEN_TEXT = new Map<string, (date: Date, locale_: string) => string>([
  ['YYYY', date => String(date.getFullYear())],
  ['MMMM', (date, locale_) => part(date, locale_, { month: 'long' })],
  ['MMM', (date, locale_) => part(date, locale_, { month: 'short' })],
  ['MM', date => pad(date.getMonth() + 1)],
  ['M', date => String(date.getMonth() + 1)],
  ['DD', date => pad(date.getDate())],
  ['D', date => String(date.getDate())],
  ['dddd', (date, locale_) => part(date, locale_, { weekday: 'long' })],
  // `ddd` is compared with English names (`disabledDates` takes 'Sat', 'Sun', ...).
  ['ddd', date => part(date, 'en-US', { weekday: 'short' })],
])

function formatDate(date: Date, format: string, locale_: string | null = null): string {
  const loc = locale_ ?? locale()
  // The nav title: let Intl order the month and year for the locale.
  if (format === 'MMMM YYYY') return part(date, loc, { month: 'long', year: 'numeric' })
  return format.replace(TOKENS, token => TOKEN_TEXT.get(token)!(date, loc))
}

const DURATION_UNITS: Record<string, number> = {
  y: 365 * DAY_MS,
  w: 7 * DAY_MS,
  d: DAY_MS,
  h: 3_600_000,
  m: 60_000,
  s: 1000,
}

/** The milliseconds of a unit name, by its first letter; 'month' and 'minute' share one. */
function durationUnit(name: string): number {
  if (/^mo/i.test(name)) return 30 * DAY_MS
  return DURATION_UNITS[name.charAt(0)] ?? DAY_MS
}

function normalizeDuration(value: unknown): number | null | undefined {
  if (value === null) return null
  if (isNumber(value)) return value
  if (isString(value)) {
    const [, quantity = '', unit = 'd'] = value.match(/(\d+)\s*([a-z]*)/i) ?? []
    return parseInt(quantity, 10) * durationUnit(unit)
  }
  return undefined
}

/** 0 (Sunday) to 6, from `Intl.Locale`'s week info where the browser has it. */
function localeStartOfWeek(name: string): number {
  try {
    const loc = new Intl.Locale(name) as Intl.Locale & {
      getWeekInfo?: () => { firstDay: number }
      weekInfo?: { firstDay: number }
    }
    const info = loc.getWeekInfo?.() ?? loc.weekInfo
    if (info) return info.firstDay % 7
  } catch {
    // An unknown locale: fall through.
  }
  return 0
}

/** How many days `weekday` is after `start`: 0 to 6. Reads a `start` of 7 as Sunday. */
function daysAfter(start: number, weekday: number): number {
  return (((weekday - start) % 7) + 7) % 7
}

function startOfWeek(day: Date, start: number): Date {
  const d = new Date(day)
  d.setDate(d.getDate() - daysAfter(start, d.getDay()))
  return d
}

function endOfWeek(day: Date, start: number): Date {
  const d = new Date(day)
  d.setDate(d.getDate() + 6 - daysAfter(start, d.getDay()))
  return d
}

/** With a unit, the ends are the start of the first unit and the end of the last one. */
function isBetween(date: Date, start: Date, end: Date, unit?: string): boolean {
  const from = unit ? startOf(start, unit) : start
  const to = unit ? endOf(end, unit) : end
  return +from <= +date && +date <= +to
}

/**
 * The calendar days between two dates, in milliseconds of 24 hours each. It ignores the time of
 * day: after a day with no midnight, the days of the calendar's grid start at 1:00.
 */
function diff(a: Date, b: Date): number {
  return Math.round((+startOf(a, 'day') - +startOf(b, 'day')) / DAY_MS) * DAY_MS
}

/**
 * An ember-power-calendar date library built on `Date` and `Intl`, with no dependencies.
 * `registerPowerCalendarControls` registers it unless the app registered one of its own.
 */
export const nativeDateLibrary: DateLibrary = {
  add,
  formatDate,
  startOf,
  endOf,
  weekday: date => date.getDay(),
  isoWeekday,
  getWeekdaysShort: () => weekdays('short'),
  getWeekdaysMin: () => weekdays('narrow'),
  getWeekdays: () => weekdays('long'),
  isAfter: (a, b) => +a > +b,
  isBefore: (a, b) => +a < +b,
  isSame,
  isBetween,
  diff,
  normalizeDate: date => (date instanceof Date ? date : undefined),
  normalizeRangeActionValue: value => ({ date: value.date }),
  normalizeMultipleActionValue: value => ({ date: value.date }),
  normalizeCalendarDay: day => day,
  withLocale: (name, fn) => {
    const previous = currentLocale
    currentLocale = name || previous
    try {
      return fn()
    } finally {
      currentLocale = previous
    }
  },
  normalizeCalendarValue: value => ({ date: value?.date }),
  normalizeDuration,
  getDefaultLocale: defaultLocale,
  localeStartOfWeek,
  startOfWeek,
  endOfWeek,
}

/** Registers the native date library, unless the app registered one already. */
export function ensureDateLibrary(): void {
  try {
    getDefaultLocale()
  } catch {
    registerDateLibrary(nativeDateLibrary)
  }
}
