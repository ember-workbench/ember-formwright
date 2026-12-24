---
'@ember-formwright/ember': patch
---

Fixes for forms, fields and lists:

- A new `@model` does not get the pending value (✓ or ✕) or the errors of the old model.
- Enter on the focused ✕ button cancels. Before, it committed the value. Enter and Escape in an
  open input method (IME) do not commit or cancel.
- The add, remove and move buttons of `f.List` are disabled in a disabled or readonly form.
- `currency` reads the digits and the minus sign of the locale. Before, an edit of a negative
  value in Swedish lost the minus, and Arabic and Persian digits stored `null`.
- A function validator can write a path in brackets: `items[0].name`.
- A field can have a name such as `constructor`. Before, the render threw an error.
