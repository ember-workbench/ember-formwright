---
'@ember-formwright/ember': minor
---

The `datetime` and `time` controls store a value with a time zone, which the JSON Schema formats
`date-time` and `time` need. **The stored text is different from before:**

- `datetime` stores a moment in UTC, `2026-01-31T14:00:00Z`, and shows it in the time zone of the
  user. Before, it stored `2026-01-31T09:00`.
- `time` stores the clock time with an offset, `09:00:00-05:00`. It keeps the offset of the value. A
  new time gets the current offset of the user. Before, it stored `09:00`.
- A value with no offset shows as before. It gets an offset when the user changes it.
- `@min` and `@max` can have an offset also.

If your app needs the local text with no time zone, register a control of your own for it.
