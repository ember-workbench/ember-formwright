# Power select

`@ember-formwright/power-select` adds searchable, async and multiple selects. They use
[ember-power-select](https://ember-power-select.com) 9.

```bash
npm install @ember-formwright/power-select ember-power-select ember-basic-dropdown ember-concurrency
```

Or copy the source into your app, so that you can change it
([Copy the source](../getting-started/copy.md)):

```bash
npx ember-formwright add power-select
```

```ts
// app/app.ts
import { registerPowerSelectControls } from '@ember-formwright/power-select'
import 'ember-basic-dropdown/styles'
import 'ember-power-select/styles'
import '@ember-formwright/power-select/theme.css' // optional: follows the Formwright theme

registerPowerSelectControls() // @control="power-select" and @control="power-select-multiple"
```

The package types these names for Glint: which paths each fits, and which args it takes. If
you register under other names, [declare them](./custom-controls.md#use-it-pass-it-or-register-it).

Dropdowns render into a wormhole. Put a wormhole in your application template, as power-select's
own docs describe:

```gts
import BasicDropdownWormhole from 'ember-basic-dropdown/components/basic-dropdown-wormhole'

<template>
  {{outlet}}
  <BasicDropdownWormhole />
</template>
```

## Searchable and multiple

`@options`, `@optionKey`, `@optionLabel` and `@storeKey` work as they do for `select` (see
[choosing from options](./built-in-controls.md#choosing-from-options)).
`power-select-multiple` stores an array, like `checkbox-group`. `field.Control` passes on any
other power-select arg, for example `@searchEnabled`, `@allowClear`, `@renderInPlace`,
`@matcher`, `@searchField`, `@closeOnSelect` or `@onOpen`. The block renders each option, and
the selected one in the trigger. Without a block, an option shows its label, and search matches
on that label.

<Example @name="controls-power-select" @title="power-select and power-select-multiple" />

The field connects power-select for you:

| Field                                 | power-select                                                        |
| ------------------------------------- | ------------------------------------------------------------------- |
| its id, so `<label for>` finds it     | `@triggerId`                                                        |
| `@label`                              | `@ariaLabel`, so the trigger has an accessible name                 |
| hint and errors                       | `@ariaDescribedBy`                                                  |
| invalid, `@required`                  | `@ariaInvalid`, `@required`                                         |
| `@disabled`, `@readonly`              | `@disabled` (power-select has no read-only state, like `select`)    |
| the stored value                      | `@selected`, the option the value or its key stands for             |
| `@onChange(selection, select, event)` | the field's change, as the option or its key (`@storeKey`)          |
| `@inline @callout`                    | `@renderInPlace={{true}}`, so the dropdown stays inside the popover |

## Options from a search

Without `@options`, give the control `@search`. This function gets the typed text and returns
the options (or a promise of them). Inline mode shows the value without its options, so give the
field a `@format`. Without one, an object value shows its label (`@optionLabel`, `label` or
`name`).

<Example @name="controls-power-select-async" @title="Async search in a callout" />

With `@storeKey` and `@search`, the control has no options in which to find the stored key.
Pass the option that the key stands for as `@selectedOption` (an array for a multiple select).
The control remembers the options that the user chooses after that.

```gts
<f.Field @for="ownerId" @control="power-select" @storeKey={{true}} as |field|>
  <field.Control @search={{this.searchUsers}} @selectedOption={{this.owner}} />
</f.Field>
```

## Keyboard

While the dropdown is open, Enter chooses the highlighted option. Escape closes the dropdown.
Neither key reaches the field. So with `@requireConfirm` or `@inline`, a choice with Enter does
not commit. The first Escape closes the dropdown and does not cancel the edit. When the dropdown
is closed, Enter commits and Escape cancels, as in any field.

## Testing

`PowerSelectHarness`, from `@ember-formwright/power-select/test-support`, drives these fields
with power-select's own test helpers. It adds `select(text)`, `search(text)`, `clear()`,
`remove(text)`, `options()`, `selected`, `isOpen` and `trigger` to
[`FieldHarness`](../going-further/testing.md#field-harnesses). Each example's **Test** tab uses
it.

<div class="callout">

**Known limits**

- The trigger is a `div` with `role="combobox"`, so the field's `<label for>` gives it no name
  by itself. The control passes `@label` as `@ariaLabel` instead. A click on the label does not
  open the dropdown.
- Power-select does not submit with a native `<form>`, because there is no `<input name>`. The
  control sets `data-fw-name` to the field's path.

</div>
