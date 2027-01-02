# @ember-formwright/ember

## 4.5.0

### Patch Changes

- bf501d2: Keep edits made during a save dirty when that save succeeds.
- ada0b91: Fixes for forms, fields and lists:

  - A new `@model` does not get the pending value (✓ or ✕) or the errors of the old model.
  - Enter on the focused ✕ button cancels. Before, it committed the value. Enter and Escape in an
    open input method (IME) do not commit or cancel.
  - The add, remove and move buttons of `f.List` are disabled in a disabled or readonly form.
  - `currency` reads the digits and the minus sign of the locale. Before, an edit of a negative
    value in Swedish lost the minus, and Arabic and Persian digits stored `null`.
  - A function validator can write a path in brackets: `items[0].name`.
  - A field can have a name such as `constructor`. Before, the render threw an error.

## 4.4.0

### Minor Changes

- 6fc0275: Icons for the built-in buttons. Each button has a role (`submit`, `reset`, `commit`, `cancel`,
  `list-add`, `list-remove`, `list-up`, `list-down`, `file-remove`, `file-retry`). Register one
  icon for each role with `registerButtonIcons(owner, icons)`, and every form shows it. `@icon` on
  `<f.Submit>`, `<f.Reset>` or `<f.Button>` changes one button. `ButtonIcon` draws the same icon
  in a button that you write. Without registered icons, nothing changes.

## 4.3.0

No changes in this release.

## 4.2.0

### Minor Changes

- e2b93de: Add `f.List`, which edits an array of objects. Each item is a nested form, keyed by its object, so an edit stays with its item when the item moves. Add, remove and move write a new array, make the form dirty, and reset puts the array back. A root error at `lines.1.quantity` shows on the quantity field of item 2. The item buttons have accessible names with the item number. Test support adds `ListHarness` and the `@list` decorator.
- b77da3a: Add `hasControl(name)`, which tells if a control is registered and never throws. `@ember-formwright/json-schema` adds `fieldsOf(schema, { hints })`, which gives one descriptor for each property of a JSON Schema: its label, its control names (best first), its options, and the fields of an object or a list item. `pickControl(names)` takes the first registered name, so an app with Joinery gets Joinery's `switch`, `date-picker` and `combobox`. `x-formwright` in the schema, and `hints` by path, set the control, label, hint, placeholder, order and hidden state of a field.
- 87f319d: Add `<SchemaForm>` and `<SchemaFields>`. `<SchemaForm @schema @model>` renders a complete form from a JSON Schema: a field for each property, with the control of its type, a nested form for each object, an `f.List` for each array of objects, and the schema as the validator. With no `@model`, it makes one from the `default` of each field. `<SchemaFields @form={{f}} @schema>` renders only the fields, inside a form that the app owns. A block field, `<s.Field @for="address">`, replaces the generated field at its path. Each `f.List` item also yields `List`. Test support adds `SchemaFormHarness`, which finds a field by its full path (`address.city`, `lines.0.sku`) and picks the harness of its control.

### Patch Changes

- 0a9039c: The homepage and the docs links are now on https://ember-workbench.dev/.

## 4.1.0

### Minor Changes

- 1ca327e: Give each save an Idempotency-Key. `@onSubmit` and `ModelAdapter.save` get a second argument, `{ idempotencyKey }`. A retry of the same data gets the same key, and a change, a reset or a success drops it. Each form of a tree has its own key. `f.state.idempotencyKey` reads the kept key. `idempotencyHeaders(key)` gives the header for `fetch`. `IdempotencyError.from(response)` reads a problem of the Idempotency Protocol. A 422 key-reused problem drops the key and shows `formwright.form.keyReused` in `<f.Errors>`. The key is made only when a save reads it, with `crypto.randomUUID` (HTTPS or `localhost`). A save with one parameter works as before.

### Patch Changes

- af82ccc: Accept Switchyard 0.8 and Harnessed 0.11. An app on these versions now gets one copy of each.

  - `@ember-formwright/ember` accepts `@switchyard-ts/core` and `@switchyard-ts/ember` at `>=0.1.0 <0.9.0`. Before, it accepted only `^0.1.0`.
  - `@ember-formwright/test-support` accepts `@harnessed-ts/core` at `^0.10.0 || ^0.11.0`.

  The ranges keep the old versions, so an app on Switchyard 0.1 or Harnessed 0.10 continues to work. The gate passes with Switchyard 0.8.0 and Harnessed 0.11.0, with no change to the code. The maintainer can change the ranges to accept only the new versions.

## 4.0.1

### Patch Changes

- 4123c2f: Publish through OIDC trusted publishing only, with the Ember Workbench release kit. Each version from this release on has npm provenance.

## 4.0.0

No changes in this release.

## 3.0.0

### Major Changes

- 28aa7fd: Forms and fields run on [Switchyard](https://joegaudet.com/switchyard/) state machines, and
  their status is a [real-enums](https://joegaudet.com/real-enums/) enum you can ask questions.

  - `f.state.status` is a `FormStatus` member, not a string: `{{#if f.state.status.isSubmitting}}`,
    `{{#if f.state.status.isNotSubmitting}}`, `state.status === FormStatus.Dirty`. Render
    `{{f.state.status.value}}` for the string; `data-status` on the form is unchanged.
  - A layout's `@field.status` is a `FieldStatus`: `idle`, `editing` or `pending` (holding a
    value awaiting ✓ or ✕). Ask it `@field.status.isPending`.
  - `FormStatus` and `FieldStatus` are exported. `FormStatus` was a type; it is now a class.
  - A nested form's `f.state.isSubmitting` reports its root's submit, as its status already did.

  See MIGRATION.md.

### Patch Changes

- be8b3df: Type checks in package source use `@sindresorhus/is` (`isString`, `isFunction`, …) instead of `typeof`, and a lint rule keeps it that way. `@sindresorhus/is` is a new runtime dependency. `isNumber` rejects `NaN`, so a `NaN` reaching a numeric check now takes the non-number branch.

## 2.0.1

### Patch Changes

- 194ca7f: The apply and cancel buttons of `@requireConfirm` and `@inline` fields draw a check and a cross
  as inline SVG (`.fw-icon`, stroked in `currentColor`) instead of the ✔ and ✘ characters, so
  they look the same in every font and follow the theme's colors. The buttons keep their
  `aria-label`s, and the icons are hidden from assistive technology.

## 2.0.0

### Major Changes

- 199233b: Fields type their control against their path. `@control` must be a control that stores what the
  path holds, and a field takes only its control's args, typed for that path. `ControlSignature`
  is split into the wiring every control gets and its own args, and registered names are declared
  in `FormwrightControls` (or `FormwrightChoiceControls<T>`, for controls whose value follows the
  path). The add-ons declare their default names. See MIGRATION.md.

### Minor Changes

- 332f045: Built-in strings are translatable. Register a translator as `translator:main` (an object with
  `locale` and `t(message, values)`) and Submit, Reset, the ✔ and ✘ buttons' names, the file
  upload's prompts, the rich-text toolbar and the date picker's trigger name all go through it;
  without one they stay English. Each package exports its messages at `./messages`, with ids
  `formwright.<component>.<name>`, and `@ember-formwright/ember` exports `translate`, `format` and
  the `Message` and `Translator` types.

  Strings that couldn't be changed before take arguments, which win over the translator:
  `@applyLabel` and `@cancelLabel` on fields; `@dropLabel`, `@dropHint`, `@retryLabel`,
  `@removeLabel`, `@uploadingLabel` and `@rejectedLabel` on the file upload control;
  `@toolbarLabel` and `@toolLabels` on the rich-text control.

  `@ember-formwright/test-support` adds `registerTranslator` and `pseudoTranslator`, to check in a
  test that every string goes through the translator.

## 1.3.0

### Minor Changes

- aad9026: Pluggable field layouts. `@layout` on a `Form` (inherited by nested forms) or a `Field` takes
  a registered name or a component; `registerLayout` and `setDefaultLayout` work like
  `registerControl` and `setDefaultAdapter`. A layout receives pre-wired parts (`Label`, `Hint`,
  `Control`, `Errors`, `Group`) and read-only field state, and places them inside the field's
  `div.fw-field`. The default layout renders the same markup as before.

  New package, `@ember-formwright/layouts`: `horizontal`, `compact` and `checkbox-after` layouts
  with their CSS, and an `Actions` bar with `left` and `right` slots.

- abc6560: New package, `@ember-formwright/power-select`: `@control="power-select"` and
  `@control="power-select-multiple"` on ember-power-select 9, with search, async options, a
  `PowerSelectHarness` (`@ember-formwright/power-select/test-support`) and theme hooks.

  In the core, inline and confirm modes now focus the element carrying the field's id, so
  controls whose focusable element isn't an input (a power-select trigger) get focus. Controls
  receive `@callout` when they render inside a callout popover. An inline field whose object
  value isn't among its options shows the value's label instead of `[object Object]`.

## 1.2.0

### Minor Changes

- 795950d: `f.state.status` names the form's state: `clean`, `dirty`, `invalid` (a submit failed
  validation) or `submitting`. The `<form>` (and a nested form's `<fieldset>`) carries it as
  `data-status`, and `FormHarness` reads it as `status`. `FormStatus` is exported for typing it.

## 1.1.0

### Minor Changes

- 7d49917: The form's interface is now typed by its `@model`:

  - `@for` on `f.Field` must be one of the model's paths, including nested (`address.city`) and
    array (`items.0.name`, `items[0].name`) paths.
  - A field's block `value` and its `@format` argument take the type at that path.
  - `f.Form` keeps its own model's type, so a nested form's fields are checked against it.
  - `ErrorMap<Model>` is keyed by the model's paths (plus `''`). `f.state.errors`,
    `@didNotSubmit` and function validators use it. A bare `ErrorMap` is still
    `Record<string, string[]>`.
  - `@onChange(path, value, model)` types `value` by `path`.
  - `form.read`, `form.commit` and `form.errorsFor` are typed by path.
  - New exported types: `Path<Model>` and `PathValue<Model, Path>`.

  Loosely typed models (`any`, `object`, index signatures) still accept any string path and
  give `unknown` values. `@adapter` no longer takes part in inferring the model type.

### Patch Changes

- b1b17bc: A nested form accepts a part of a loosely typed model as its `@model`, such as a changeset's
  `cs.address` (typed `unknown`). Its fields are typed loosely, like a loose top-level model.

## 1.0.0

### Major Changes

- a2ca3a6: Formwright 1.0: the successor to ember-foxy-forms, rebuilt as a v2 TypeScript addon for Ember
  6.12 LTS and 7. See MIGRATION.md for moving from ember-foxy-forms.
