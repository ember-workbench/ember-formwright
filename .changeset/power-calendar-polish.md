---
'@ember-formwright/power-calendar': patch
---

Fixes for the date picker and its native date library:

- `@minRange` and `@maxRange` count days correctly when the clocks change in the range.
- A range shows its last day as selected in a time zone where a day of the month has no midnight.
- `@startOfWeek={{7}}` means Sunday. Before, it stopped the page.
- A stored date that does not exist, such as `2026-02-30` or `0000-00-00`, is no date. Before, it
  showed as a different day.
- A year below 100 stays as it is. Before, `0026-03-04` showed as 1926.
- `nativeDateLibrary` adds seconds, clamps February 29 when it adds years, and reads months and
  years in a duration.
