import { isString } from '@sindresorhus/is'

/** A stored date: an ISO `YYYY-MM-DD` string, or a `Date` with `@storeDate`. */
export type DateValue = string | Date

/** A stored range. Either end may be empty. */
export interface DateRangeValue<V extends DateValue = DateValue> {
  start: V | null
  end: V | null
}

const ISO_DATE = /^(\d{4})-(\d{2})-(\d{2})/

/**
 * A local day at midnight. The `Date` constructor reads the years 0 to 99 as 1900 to 1999; this
 * does not. As there, a month or a day outside its limits goes into the next or previous one.
 */
export function localDay(year: number, month: number, day: number): Date {
  const date = new Date(2000, 0, 1)
  date.setFullYear(year, month, day)
  return date
}

/** The day of an ISO match, or `undefined` for one that does not exist, such as February 30. */
function existingDay([, year, month, day]: RegExpExecArray): Date | undefined {
  const date = localDay(Number(year), Number(month) - 1, Number(day))
  return date.getMonth() === Number(month) - 1 && date.getDate() === Number(day) ? date : undefined
}

/**
 * The calendar day a value stands for, as a local `Date` at midnight: from a `Date`, or from
 * a string starting with `YYYY-MM-DD` (the time, if any, is ignored). Anything else is
 * `undefined`.
 */
export function toDate(value: unknown): Date | undefined {
  if (value instanceof Date) {
    return isNaN(+value)
      ? undefined
      : localDay(value.getFullYear(), value.getMonth(), value.getDate())
  }
  if (isString(value)) {
    const match = ISO_DATE.exec(value)
    if (match) return existingDay(match)
  }
  return undefined
}

/** A local `Date` as `YYYY-MM-DD`. */
export function toIsoDate(date: Date): string {
  const pad = (n: number, length = 2) => String(n).padStart(length, '0')
  return `${pad(date.getFullYear(), 4)}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`
}

/** Both ends of a stored range, as dates. */
export function toDateRange(value: unknown): { start: Date | undefined; end: Date | undefined } {
  const range = (value ?? {}) as Partial<DateRangeValue>
  return { start: toDate(range.start), end: toDate(range.end) }
}

/** How a date is formatted for display. */
export interface FormatOptions {
  /** A BCP 47 locale; default the browser's. */
  locale?: string
  /** `Intl.DateTimeFormat` options; default `{ dateStyle: 'medium' }`. */
  format?: Intl.DateTimeFormatOptions
}

const DEFAULT_FORMAT: Intl.DateTimeFormatOptions = { dateStyle: 'medium' }

function formatter({ locale, format }: FormatOptions): Intl.DateTimeFormat {
  return new Intl.DateTimeFormat(locale, format ?? DEFAULT_FORMAT)
}

/**
 * A stored date as text, e.g. "Mar 4, 2026"; empty for no date. Pass it to a field's
 * `@format` for inline mode.
 */
export function formatDate(value: unknown, options: FormatOptions = {}): string {
  const date = toDate(value)
  return date ? formatter(options).format(date) : ''
}

/**
 * A stored range as text, e.g. "Mar 4 – 9, 2026"; one end with a dash when the other is
 * empty, and empty for no range.
 */
export function formatDateRange(value: unknown, options: FormatOptions = {}): string {
  const { start, end } = toDateRange(value)
  const f = formatter(options)
  if (start && end) return f.formatRange(start, end)
  if (start) return `${f.format(start)} –`
  if (end) return `– ${f.format(end)}`
  return ''
}
