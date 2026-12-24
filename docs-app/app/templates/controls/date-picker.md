# Date picker

`@ember-formwright/power-calendar` adds a date picker and a date-range picker. They use
[ember-power-calendar](https://ember-power-calendar.com) 2 and ember-basic-dropdown. The package
calculates dates with the browser's `Date` and `Intl`, so there is no date library to install.

```bash
npm install @ember-formwright/power-calendar ember-power-calendar ember-basic-dropdown ember-concurrency
```

Or copy the source into your app, so that you can change it
([Copy the source](../getting-started/copy.md)):

```bash
npx ember-formwright add power-calendar
```

```ts
// app/app.ts
import { registerPowerCalendarControls } from '@ember-formwright/power-calendar'
import 'ember-basic-dropdown/styles'
import '@ember-formwright/power-calendar/theme.css' // optional: follows the Formwright theme

registerPowerCalendarControls() // @control="date-picker" and @control="date-range"
```

The package types these names for Glint: which paths each fits, and which args it takes. If
you register under other names, [declare them](./custom-controls.md#use-it-pass-it-or-register-it).

The calendar opens in a dropdown, which renders into a wormhole. Put a wormhole in your
application template, as for [power select](./power-select.md):

```gts
import BasicDropdownWormhole from 'ember-basic-dropdown/components/basic-dropdown-wormhole'

<template>
  {{outlet}}
  <BasicDropdownWormhole />
</template>
```

## A day, and a range

The trigger is a button that shows the value, formatted with `Intl.DateTimeFormat` in the
field's `@locale`. A date-picker stores an ISO `YYYY-MM-DD` string. A date-range stores
`{ start, end }` when the user has chosen both ends. The first click starts the range, and the
second click ends it (in either order). If the user closes the calendar between the clicks, the
old range stays.

<Example @name="controls-date-picker" @title="date-picker and date-range" />

Both read a `Date` or a string that starts with `YYYY-MM-DD`. To change how they behave, give
`field.Control` these arguments:

| Argument                 |                                                                                        |
| ------------------------ | -------------------------------------------------------------------------------------- |
| `@storeDate`             | Store `Date`s (at local midnight), not ISO strings, for example for `@attr('date')`    |
| `@dateFormat`            | `Intl.DateTimeFormat` options for the trigger. Default `{ dateStyle: 'medium' }`       |
| `@disabledDates`         | Days that the user cannot choose: dates, or weekday names (`'Sat'`, `'Sun'`)           |
| `@startOfWeek`           | 0 (Sunday) to 6. Default: the locale's                                                 |
| `@renderInPlace`         | Render the calendar inside the field instead of the wormhole                           |
| `@minRange`, `@maxRange` | date-range: the shortest and longest range, in days. Default: none; one day is a range |

The field's `@min` and `@max` (ISO strings or dates) disable the days outside them.

The field connects the control for you:

| Field                             | date-picker                                                        |
| --------------------------------- | ------------------------------------------------------------------ |
| its id, so `<label for>` finds it | the trigger `<button>`                                             |
| `@label`                          | the trigger's `aria-label`: the label, then the value it shows     |
| hint and errors                   | `aria-describedby`                                                 |
| invalid                           | `aria-invalid`                                                     |
| `@disabled`, `@readonly`          | a disabled trigger (there is no read-only calendar, like `select`) |
| `@inline @callout`                | the calendar renders in place, inside the popover                  |

## Inline, in a callout

Inline mode shows the value as text. Give the field a `@format`. `formatDate` and
`formatDateRange` read whatever the control stores. They take a locale and
`Intl.DateTimeFormat` options.

<Example @name="controls-date-picker-inline" @title="@storeDate, @min, @max and weekends off, in a callout" />

```ts
import { formatDate, formatDateRange } from '@ember-formwright/power-calendar'

const longDate = (value: Date | null) => formatDate(value, { format: { dateStyle: 'full' } })
const stay = (value: DateRangeValue | null) => formatDateRange(value) // "Mar 4 – 9, 2026"
```

## Keyboard

Enter or Space on the trigger opens the calendar. Focus moves to the selected day (or today).
Arrow keys move between days and across months. Enter chooses a day. When you choose a day, the
calendar closes and focus goes back to the trigger. For a range, this happens when you choose
its end.

While the calendar is open, Enter and Escape belong to it. They do not reach the field. So with
`@requireConfirm` or `@inline`, a choice with Enter does not commit. The first Escape closes the
calendar and does not cancel the edit. When the calendar is closed, Enter commits and Escape
cancels, as in any field.

## Testing

`DatePickerHarness`, from `@ember-formwright/power-calendar/test-support`, drives both
controls. `select(isoDate)` opens the calendar, pages to the month and clicks the day.
`selectRange(start, end)` chooses both ends. It extends
[`FieldHarness`](../going-further/testing.md#field-harnesses). It also has `text`, `isOpen`,
`open()`, `close()`, `month`, `nextMonth()`, `previousMonth()`, `day(isoDate)` and
`isDayDisabled(isoDate)`. Each example's **Test** tab uses it.

<div class="callout">

**Known limits**

- The calendar works in local time. A stored `Date` is the local midnight of the chosen day.
  An ISO string has no time zone.
- The trigger is a `<button>`. It does not take part in a native form submit. The control sets
  `data-fw-name` to the field's path.
- An app that registers its own power-calendar date library (moment, luxon) keeps it. The
  controls then format the calendar with that library.

</div>
