# Built-in controls

Pick a control with `@control`. Every control gets the same setup from its field. It gets an id
that the label points at, the value and `onChange`. It also gets disabled/readonly/required,
`aria-invalid` and `aria-describedby`.

Each field's path must hold what its control stores (see
[Typed controls](../building-forms/fields.md#typed-controls)).

| `@control`                                                     | Renders                                         | Stores                                                                 |
| -------------------------------------------------------------- | ----------------------------------------------- | ---------------------------------------------------------------------- |
| `input` (default), `email`, `password`, `url`, `tel`, `search` | `<input type="…">`                              | string                                                                 |
| `date`                                                         | `<input type="date">`                           | string (`2026-01-31`)                                                  |
| `datetime`                                                     | `<input type="datetime-local">`                 | string, in UTC (`2026-01-31T14:00:00Z`)                                |
| `time`                                                         | `<input type="time">`                           | string, with an offset (`09:00:00-05:00`)                              |
| `color`                                                        | `<input type="color">`                          | string (`#rrggbb`)                                                     |
| `number`                                                       | `<input type="number">`                         | number, or `null` when empty                                           |
| `range`                                                        | `<input type="range">`                          | number                                                                 |
| `currency`                                                     | a text input formatted with `Intl.NumberFormat` | number, or `null`                                                      |
| `textarea`                                                     | `<textarea>`                                    | string                                                                 |
| `select`                                                       | `<select>`                                      | the option (or its key, with `@storeKey`), or `null` for the blank one |
| `radio`                                                        | a `<fieldset>` of radios                        | the option (or its key)                                                |
| `checkbox`                                                     | `<input type="checkbox">`                       | boolean                                                                |
| `checkbox-group`                                               | a `<fieldset>` of checkboxes                    | an array of options (or keys)                                          |

## Text

<Example @name="controls-text" @title="Text-like inputs" @noModel={{true}} />

## Dates and times

`datetime` stores a moment in UTC, and shows it in the time zone of the user. `time` stores the
clock time and its offset. When the value has an offset, `time` keeps it. A new time gets the
current offset of the user. These are the JSON Schema formats `date-time` and `time`.

A stored value with no offset shows as it is. It gets an offset when the user changes it. `@min`
and `@max` take the same forms as the value.

An empty `date`, `datetime` or `time` stores an empty text.

## Numbers and money

`number` stores a number (or `null` when empty). `range` always stores a number. `currency`
shows the amount in the format of its `@locale` and `@currency`. It accepts typed input in that
locale (with its decimal separator), and stores a number.

<Example @name="controls-numbers" @title="number, range, currency" />

## Long text

`@maxLength` caps the length. `@showCount` shows a live counter. Assistive technology announces
it politely.

<Example @name="controls-textarea" @title="textarea with a counter" />

## Choosing from options

`select`, `radio` and `checkbox-group` take `@options`: primitives or objects.

- **The key** identifies an option and becomes its `value` in the DOM. It is `@optionKey` (a
  property name or a function), or `id`, or `value`, or the option itself.
- **The label** is `@optionLabel`, or `label`, or `name`, or the option itself.
- **The stored value** is the option itself, unless `@storeKey` asks for only its key.
- **Disabled options** are objects with `disabled: true`.
- A value that is not among the options still shows in a select. The select does not silently
  pick another option.

<Example @name="controls-select" @title="select" />

<Example @name="controls-radio" @title="radio" />

## Checkboxes

`checkbox` stores a boolean. `checkbox-group` stores an array. `@max` sets the maximum number of
checked boxes. At the maximum, the other checkboxes become disabled.

<Example @name="controls-checkboxes" @title="checkbox and checkbox-group" />

<div class="callout">

**Coming from ember-foxy-forms**

`ff-checkbox-select` is `checkbox-group`, `@selectionMax` is `@max`, `@idKey`/`@labelKey` are
`@optionKey`/`@optionLabel`, and `@storeAsPrimitive` is `@storeKey`. The comma-separated string
form of `@values` is gone. Pass an array to `@options`. `ff-multiple-input` is gone. To edit an
object with one control, see [custom controls](custom-controls.md).

</div>
