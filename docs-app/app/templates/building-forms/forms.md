# Forms

Everything a `<Form>` can do, argument by argument.

## Disabled and readonly

`@disabled` and `@readonly` reach every field, including those in nested forms. Readonly inputs
stay focusable and copyable. A control that has no readonly state (select, radio, checkbox)
becomes disabled instead.

<Example @name="form-states" @title="Disabled and readonly" />

## Auto-submit

With `@autoSubmit`, every committed change submits the form. Use it for settings pages, toggles
and anything else that saves as you go. When a change occurs during a save, the form saves again
after that save finishes. So the last value always reaches the server.

<Example @name="auto-submit" @title="Saves as you go" />

## Inline editing

`@inline` shows each field's value as text. A click on the value opens the control. ✓ (or Enter)
applies the change. With `@callout`, the control opens in a native
[popover](https://developer.mozilla.org/docs/Web/API/Popover_API). CSS anchor positioning
attaches the popover to the value, so you do not need a positioning library. Esc or a click
outside cancels.

<Example @name="inline-editing" @title="Click a value to edit it" />

## Confirming changes

`@requireConfirm` holds each change until the user applies it with ✓ or Enter. ✕ or Esc
discards it. Use it when every write is expensive, or when a half-typed value must never reach
the model. A field can opt in or out with its own `@requireConfirm`.

<Example @name="require-confirm" @title="Apply or cancel each change" />

## States

A form is always in one of four states. Read the state as `f.state.status`, or as `data-status`
on the `<form>` for CSS and tests.

| Status       | When                                                                         | Leaves when                                 |
| ------------ | ---------------------------------------------------------------------------- | ------------------------------------------- |
| `clean`      | Every field matches its baseline: the value it rendered with, or last saved. | A value changes.                            |
| `dirty`      | A field differs from its baseline.                                           | You submit, reset, or put the value back.   |
| `invalid`    | A submit failed validation. The form re-validates on every change.           | You fix the errors (`dirty`), or you reset. |
| `submitting` | The save is in progress, and `<f.Submit>` is busy.                           | The save finishes.                          |

A successful save makes the submitted values the new baseline. Edits made during the save stay
dirty until the next successful save or reset.

<Example @name="form-status" @title="Watch the status change" />

The same machine runs with every data layer. Only the place where the pending changes live is
different. The
[Changesets](../going-further/changesets.md#one-state-machine-three-data-layers) page animates
the machine with the default adapter, WarpDrive and ember-changeset. A nested form reports its
own status on its fieldset. It shares its root's `submitting` and `invalid`.

### Asking the status: `is` and `isNot`

`f.state.status` is a `FormStatus`, a [real-enums](https://ember-workbench.dev/real-enums/) enum, not
a string. Do not compare strings. Ask the status a question:

```hbs
{{#if f.state.status.isSubmitting}}Saving…{{/if}}
{{#if f.state.status.isInvalid}}Fix the errors above.{{/if}}
{{#if f.state.status.isNotSubmitting}}<f.Reset />{{/if}}
```

| Predicate                         | True when the status is…     |
| --------------------------------- | ---------------------------- |
| `isClean`, `isNotClean`           | `clean` / anything else      |
| `isDirty`, `isNotDirty`           | `dirty` / anything else      |
| `isInvalid`, `isNotInvalid`       | `invalid` / anything else    |
| `isSubmitting`, `isNotSubmitting` | `submitting` / anything else |

In code, compare the status with a member: `state.status === FormStatus.Dirty`. To show the
status, render `{{f.state.status.value}}` (the plain string, `dirty`). Glint does not accept the
enum itself as text. `status.label` is `Dirty`, and `FormStatus.values` lists all four, in order.

### Events

A [Switchyard](https://ember-workbench.dev/switchyard/) state machine with two parallel regions runs
under the status. `submission` moves a submit through `idle`, `validating` and `saving`.
`validity` records whether a submit failed validation. The form sends these events to the
machine:

| Event     | When                                    | Transition                                             |
| --------- | --------------------------------------- | ------------------------------------------------------ |
| `submit`  | `<f.Submit>`, Enter, `f.state.submit()` | `submission`: `idle` → `validating`                    |
| `invalid` | validation found errors                 | `submission` → `idle`; `validity` → `failed`           |
| `cancel`  | `@willSubmit` returned false, or threw  | `submission` → `idle`                                  |
| `save`    | validation passed                       | `submission`: `validating` → `saving`                  |
| `saved`   | every form in the tree saved            | `submission` → `idle`; `validity` → `unchecked`        |
| `failed`  | a save threw                            | `submission` → `idle`                                  |
| `reset`   | `<f.Reset>`, `f.state.reset()`          | `validity` → `unchecked`; a save in progress continues |

`status` is `submitting` while `submission` is `saving`. It is `invalid` while `validity` is
`failed` and errors remain. The machine keeps a failed validation until the next save or reset.
So the form re-validates on each change, even across a failed save. A submit that starts during
another submit joins that submit. With `@autoSubmit`, a change during a save causes one more
save after that save finishes.

Clean and dirty are not states of the machine. To find them, the form compares each value with
its baseline. So a change from outside the form still counts.

### Field status

Each field has a status too. It covers the time after you choose a value and before you apply
it. A layout reads it as `@field.status`, a `FieldStatus`:

| Status    | When                                                                    |
| --------- | ----------------------------------------------------------------------- |
| `idle`    | Showing its value, or a live control that writes straight to the model. |
| `editing` | Its inline editor is open. It can hold a value that waits for ✓ or ✕.   |
| `pending` | It holds a value that waits for ✓ or ✕, outside an inline editor.       |

A field has four events. `edit` opens the inline editor. `change` holds a value, when the field
needs a confirm. `commit` writes the value, on ✓ or Enter. `cancel` comes from ✕, Esc or a reset.
Ask the status `status.isPending`, `status.isNotIdle` and the other predicates, as with the form.

<Example @name="field-status" @title="A field holding a value" />

## Lifecycle hooks

With hooks, your app can react to what the form does. Submit the example empty. Then submit it
with an email, and see the order in which the hooks run.

<Example @name="lifecycle" @title="Hooks, in order" @noModel={{true}} />

| Hook                            | When                                                                                                       |
| ------------------------------- | ---------------------------------------------------------------------------------------------------------- |
| `@onChange(path, value, model)` | After the form writes each value to the model.                                                             |
| `@didNotSubmit(errors)`         | Validation stopped a submit. Focus moved to the first invalid field.                                       |
| `@willSubmit(model)`            | Validation passed. Return `false` (or a promise of `false`) to cancel, for example after a confirm dialog. |
| `@onSubmit(model)`              | Saves. Default: the adapter's save.                                                                        |
| `@didSubmit(model)`             | The save (and nested saves) succeeded.                                                                     |
| `@failedSubmit(error)`          | The save threw. Without this hook, the form throws the error again.                                        |
| `@willReset(model)`             | Return `false` to cancel a reset.                                                                          |
| `@didReset(model)`              | After a reset.                                                                                             |

## Everything else

| Argument          |                                                                                                    |
| ----------------- | -------------------------------------------------------------------------------------------------- |
| `@model`          | The object that the form edits.                                                                    |
| `@name`           | Names the form for tests: `data-test-fw-form="<name>"`. Default `"form"`.                          |
| `@adapter`        | Reads, writes, saves and rolls back the model. See [Data layers](../going-further/data-layers.md). |
| `@validator`      | A Standard Schema or a function. See [Validation](validation.md).                                  |
| `@resetOnDestroy` | Roll back unsaved changes on teardown. Default `true`.                                             |
| `@legend`         | Nested forms only: the fieldset's legend.                                                          |

Any HTML attribute that you add (`class`, `id`, `aria-*`) goes on the `<form>` element.

<div class="callout">

**What happened to …?**

ember-foxy-forms also had notifications (`@successfulSubmitMessage` and related arguments) and a
navigation guard. It also had a destroy button, BEM and CSS-grid class options, testing classes
and global settings in `config/environment.js`. Formwright leaves those to your app.

Notify from `@didSubmit` and `@failedSubmit`. Guard routes with `f.state.isDirty`. Style with
the stable `.fw-*` classes and `data-*` states. Test with the `data-test-fw-*` selectors. The
[migration guide](https://github.com/ember-workbench/ember-formwright/blob/main/MIGRATION.md) has a
recipe for each.

</div>
