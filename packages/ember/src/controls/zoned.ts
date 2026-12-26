// The native `datetime-local` and `time` inputs have no time zone. These functions change their
// values to and from the RFC 3339 forms that JSON Schema and most APIs use.

/** The offset at the end of a time: `Z` or `+05:30`. */
const OFFSET = /(?:z|[+-]\d\d:\d\d)$/i

/** `:00` or `:00.000` after the minutes: a native input does not write it. */
const NO_SECONDS = /^(.*\d\d:\d\d):00(?:\.0+)?$/

const pad = (n: number, length = 2): string => String(n).padStart(length, '0')

/** The offset of a stored value, if it has one. */
export function offsetOf(value: string): string | undefined {
  return OFFSET.exec(value)?.[0]
}

/** The offset of the user now. */
function localOffset(): string {
  const minutes = -new Date().getTimezoneOffset()
  if (minutes === 0) return 'Z'
  const size = Math.abs(minutes)
  return `${minutes < 0 ? '-' : '+'}${pad(Math.floor(size / 60))}:${pad(size % 60)}`
}

/** A moment as the text of a `datetime-local` input, in the time zone of the user. */
export function toLocalInput(value: string): string {
  // A value with no offset is the local time already.
  if (!offsetOf(value)) return value
  const date = new Date(value)
  if (Number.isNaN(date.getTime())) return value
  const day = [pad(date.getFullYear(), 4), pad(date.getMonth() + 1), pad(date.getDate())].join('-')
  const time = [date.getHours(), date.getMinutes(), date.getSeconds()].map(n => pad(n)).join(':')
  return `${day}T${time}.${pad(date.getMilliseconds(), 3)}`
    .replace(NO_SECONDS, '$1')
    .replace(/\.000$/, '')
}

/** The text of a `datetime-local` input as a moment in UTC: `2026-01-31T14:00:00Z`. */
export function fromLocalInput(raw: string): string {
  const date = new Date(raw)
  return Number.isNaN(date.getTime()) ? raw : date.toISOString().replace('.000Z', 'Z')
}

/** A stored time as the text of a `time` input: the clock time, as it is written. */
export function toTimeInput(value: string): string {
  return value.replace(OFFSET, '').replace(NO_SECONDS, '$1')
}

/** The text of a `time` input with its seconds and an offset: `14:00:00-05:00`. */
export function fromTimeInput(raw: string, offset = localOffset()): string {
  if (raw === '') return raw
  return `${/^\d\d:\d\d$/.test(raw) ? `${raw}:00` : raw}${offset}`
}
