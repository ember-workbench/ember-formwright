import { afterEach, describe, it } from 'node:test'
import assert from 'node:assert/strict'
import { nativeDateLibrary as lib } from '../src/date-library.ts'
import { toDate, toIsoDate } from '../src/dates.ts'

const TZ = process.env.TZ
const inZone = zone => {
  process.env.TZ = zone
}
afterEach(() => {
  if (TZ === undefined) delete process.env.TZ
  else process.env.TZ = TZ
})

/** A local date and time as text, so a failure shows no UTC offset. */
const local = d =>
  `${toIsoDate(d)} ${[d.getHours(), d.getMinutes(), d.getSeconds(), d.getMilliseconds()].join(':')}`

describe('add', () => {
  const from = new Date(2026, 0, 31, 10, 20, 30, 40)
  const cases = [
    [1, 'year', '2027-01-31 10:20:30:40'],
    [1, 'month', '2026-02-28 10:20:30:40'],
    [-2, 'months', '2025-11-30 10:20:30:40'],
    [1, 'week', '2026-02-07 10:20:30:40'],
    [-1, 'day', '2026-01-30 10:20:30:40'],
    [15, 'hours', '2026-02-01 1:20:30:40'],
    [45, 'minute', '2026-01-31 11:5:30:40'],
    [5, 'millisecond', '2026-01-31 10:20:30:45'],
  ]
  for (const [quantity, unit, expected] of cases) {
    it(`adds ${quantity} ${unit}`, () => {
      assert.equal(local(lib.add(from, quantity, unit)), expected)
      assert.equal(local(from), '2026-01-31 10:20:30:40', 'the date that came in stays as it was')
    })
  }

  it('adds seconds', () => {
    assert.equal(local(lib.add(from, 45, 'seconds')), '2026-01-31 10:21:15:40')
  })

  it('clamps a year from February 29, as moment and luxon do', () => {
    assert.equal(toIsoDate(lib.add(new Date(2028, 1, 29), 1, 'year')), '2029-02-28')
    assert.equal(toIsoDate(lib.add(new Date(2028, 1, 29), -4, 'years')), '2024-02-29')
  })
})

describe('startOf, endOf and isSame', () => {
  const at = new Date(2026, 6, 15, 15, 30) // a Wednesday
  const cases = [
    ['year', '2026-01-01', '2026-12-31'],
    ['month', '2026-07-01', '2026-07-31'],
    ['week', '2026-07-12', '2026-07-18'],
    ['day', '2026-07-15', '2026-07-15'],
  ]
  for (const [unit, first, last] of cases) {
    it(`${unit}`, () => {
      lib.withLocale('en-US', () => {
        assert.equal(local(lib.startOf(at, unit)), `${first} 0:0:0:0`)
        assert.equal(local(lib.endOf(at, `${unit}s`)), `${last} 23:59:59:999`)
        const start = toDate(first)
        const end = toDate(last)
        assert.equal(lib.isSame(at, start, unit), true)
        assert.equal(lib.isSame(at, end, unit), true)
        assert.equal(lib.isSame(at, lib.add(start, -1, 'day'), unit), false)
        assert.equal(lib.isSame(at, lib.add(end, 1, 'day'), unit), false)
      })
    })
  }

  it('isSame compares the year too', () => {
    assert.equal(lib.isSame(at, new Date(2025, 6, 15), 'day'), false)
    assert.equal(lib.isSame(at, new Date(2025, 6, 15), 'month'), false)
  })

  it('isSame is false for a value that is not a date', () => {
    assert.equal(lib.isSame(at, 'Sat', 'day'), false)
    assert.equal(lib.isSame('Sat', at, 'day'), false)
    assert.equal(lib.isSame(new Date(NaN), new Date(NaN), 'day'), false)
  })
})

describe('formatDate', () => {
  const date = new Date(2026, 2, 4) // a Wednesday
  const cases = [
    ['YYYY-MM-DD', '2026-03-04'],
    ['M/D', '3/4'],
    ['MMMM', 'mars'],
    ['MMM', 'mars'],
    ['dddd D', 'mercredi 4'],
    ['ddd', 'Wed'],
    ['MMMM YYYY', 'mars 2026'],
    ['[x] constructor', '[x] constructor'],
  ]
  for (const [format, expected] of cases) {
    it(format, () => assert.equal(lib.formatDate(date, format, 'fr'), expected))
  }

  it('has a long and a short month name', () => {
    const july = new Date(2026, 6, 14)
    assert.equal(lib.formatDate(july, 'MMM MMMM', 'en-US'), 'Jul July')
  })

  it('puts the month and the year of the title in the order of the locale', () => {
    assert.equal(lib.formatDate(date, 'MMMM YYYY', 'ja'), '2026年3月')
  })

  it('uses the locale of withLocale, then the locale before it', () => {
    lib.withLocale('fr', () => {
      assert.equal(lib.formatDate(date, 'dddd', null), 'mercredi')
      lib.withLocale('de', () => assert.equal(lib.formatDate(date, 'dddd', null), 'Mittwoch'))
      assert.equal(lib.formatDate(date, 'dddd', null), 'mercredi')
    })
  })
})

describe('normalizeDuration', () => {
  const DAY = 86_400_000
  const cases = [
    [null, null],
    [undefined, undefined],
    [{}, undefined],
    [5, 5],
    ['3', 3 * DAY],
    ['2 weeks', 14 * DAY],
    ['2 days', 2 * DAY],
    ['3h', 3 * 3_600_000],
    ['5 minutes', 5 * 60_000],
    ['7s', 7000],
    ['none', NaN],
  ]
  for (const [value, expected] of cases) {
    it(JSON.stringify(value) ?? 'undefined', () =>
      assert.deepEqual(lib.normalizeDuration(value), expected),
    )
  }

  it('reads months and years, as moment does', () => {
    assert.equal(lib.normalizeDuration('1 month'), 30 * DAY)
    assert.equal(lib.normalizeDuration('2 years'), 730 * DAY)
  })
})

describe('the first day of the week', () => {
  const wednesday = new Date(2026, 6, 15)

  it('finds the start and the end of the week', () => {
    assert.equal(toIsoDate(lib.startOfWeek(wednesday, 0)), '2026-07-12')
    assert.equal(toIsoDate(lib.endOfWeek(wednesday, 0)), '2026-07-18')
    assert.equal(toIsoDate(lib.startOfWeek(wednesday, 4)), '2026-07-09')
    assert.equal(toIsoDate(lib.endOfWeek(wednesday, 4)), '2026-07-15')
    assert.equal(toIsoDate(lib.startOfWeek(wednesday, 3)), '2026-07-15')
  })

  it(
    'reads 7 as Sunday, and does not loop for a value that is not a day',
    { timeout: 2000 },
    () => {
      assert.equal(toIsoDate(lib.startOfWeek(wednesday, 7)), '2026-07-12')
      assert.equal(toIsoDate(lib.endOfWeek(wednesday, 7)), '2026-07-18')
      assert.equal(toIsoDate(lib.startOfWeek(wednesday, -1)), '2026-07-11')
      assert.ok(isNaN(+lib.startOfWeek(wednesday, NaN)))
      assert.ok(isNaN(+lib.endOfWeek(new Date(NaN), 0)))
    },
  )
})

describe('daylight saving time', () => {
  const DAY = 86_400_000

  it('diff counts calendar days', () => {
    inZone('America/New_York')
    // The clocks go back on November 1, and forward on March 8.
    assert.equal(lib.diff(new Date(2026, 10, 5), new Date(2026, 9, 29)), 7 * DAY)
    assert.equal(lib.diff(new Date(2026, 2, 12), new Date(2026, 2, 5)), 7 * DAY)
    assert.equal(lib.diff(new Date(2026, 2, 5), new Date(2026, 2, 12)), -7 * DAY)
  })

  it('diff counts calendar days after a day that has no midnight', () => {
    inZone('America/Santiago')
    // The day of September 6 starts at 1:00, so the grid of the calendar goes on at 1:00.
    const start = new Date(2026, 8, 3)
    let inGrid = new Date(2026, 7, 31)
    for (let days = -3; days <= 10; days++) {
      assert.equal(lib.diff(inGrid, start) / DAY, days, toIsoDate(inGrid))
      assert.equal(lib.diff(start, inGrid) / DAY, 0 - days, toIsoDate(inGrid))
      inGrid = lib.add(inGrid, 1, 'day')
    }
    // The next month of the grid starts at midnight again.
    assert.equal(lib.diff(new Date(2026, 9, 1), inGrid) / DAY, 17)
  })

  it('isBetween by day has the last day of a range where midnight does not exist', () => {
    inZone('America/Santiago')
    // The day of September 6 starts at 1:00, so the grid of the calendar goes on at 1:00.
    const inGrid = lib.add(lib.add(new Date(2026, 8, 5), 1, 'day'), 4, 'day')
    assert.equal(inGrid.getHours(), 1)
    const [start, end] = [new Date(2026, 8, 7), new Date(2026, 8, 10)]
    assert.equal(lib.isBetween(inGrid, start, end, 'day', '[]'), true)
    assert.equal(lib.isBetween(new Date(2026, 8, 11), start, end, 'day', '[]'), false)
    assert.equal(lib.isBetween(new Date(2026, 8, 6, 12), start, end, 'day', '[]'), false)
    assert.equal(lib.isBetween(inGrid, start, end), false, 'without a unit it compares the times')
  })
})

describe('toDate and toIsoDate', () => {
  it('has no date for a day that does not exist', () => {
    for (const no of ['2026-02-30', '2026-13-01', '0000-00-00', '2026-04-31T10:00Z']) {
      assert.equal(toDate(no), undefined, no)
    }
    assert.equal(toIsoDate(toDate('2028-02-29')), '2028-02-29')
  })

  it('keeps a year below 100', () => {
    assert.equal(toDate('0026-03-04').getFullYear(), 26)
    assert.equal(toIsoDate(toDate('0026-03-04')), '0026-03-04')
    const early = toDate('0026-03-04')
    assert.equal(toIsoDate(lib.startOf(early, 'month')), '0026-03-01')
    assert.equal(toIsoDate(lib.endOf(early, 'month')), '0026-03-31')
    assert.equal(toIsoDate(toDate(early)), '0026-03-04')
    assert.equal(toIsoDate(lib.add(early, 1, 'month')), '0026-04-04')
  })
})
