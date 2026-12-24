# Data layers

The core edits any object through a `ModelAdapter`. The default adapter reads and writes with
Ember's `get`/`set` and saves with `model.save()` if there is one. That covers plain objects,
`@tracked` classes and most records. Other adapters add more data layers.

```ts
interface ModelAdapter<M> {
  get(model: M, path: string): unknown
  set(model: M, path: string, value: unknown): void
  save?(model: M): unknown // submit
  rollback?(model: M): void // reset
  errorsFor?(model: M, path: string): string[] // server errors; '' is form-level
  needsSave?(model: M): boolean // should a nested form save this model?
}
```

Without `rollback`, a reset uses Formwright's own baseline. See [Rolling back](#rolling-back).

Use one per form with `@adapter`, or for every form with `setDefaultAdapter()` at boot.

## WarpDrive and ember-data

```bash
npm install @ember-formwright/warp-drive
```

```ts
// app/app.ts
import { setDefaultAdapter } from '@ember-formwright/ember'
import { warpDriveAdapter } from '@ember-formwright/warp-drive'

setDefaultAdapter(warpDriveAdapter)
```

| The form does      | The record gets                                                                          |
| ------------------ | ---------------------------------------------------------------------------------------- |
| submit             | `record.save()`                                                                          |
| reset              | `record.rollbackAttributes()`                                                            |
| show field errors  | `record.errors.errorsFor(path)`, so server-side validation errors appear on their fields |
| show form errors   | `record.errors.errorsFor('base')` in `<f.Errors />`                                      |
| save a nested form | when `hasDirtyAttributes`, `isNew` or `isDeleted`                                        |

### Idempotent saves

The adapter gives the key of the form to the save:
`record.save({ adapterOptions: { idempotencyKey } })`. Send it as the `Idempotency-Key` header,
so a retry after a lost response does not save the record two times. See
[Idempotent submits](./idempotency.md).

A legacy adapter (`JSONAPIAdapter` or `RESTAdapter`) sends its own requests. Wrap it with
`idempotentAdapter`:

```ts
// app/adapters/application.ts
import { JSONAPIAdapter } from '@warp-drive/legacy/adapter/json-api'
import { idempotentAdapter } from '@ember-formwright/warp-drive'

export default class ApplicationAdapter extends idempotentAdapter(JSONAPIAdapter) {}
```

- A create or an update sends the key. `RESTAdapter` updates with PUT, so add PUT to the
  `methods` of the middleware.
- A 409 [in-progress](./idempotency.md#in-progress) problem waits for `Retry-After` and tries
  again, 3 times at most.
- A problem of the protocol becomes an `IdempotencyError`, so a
  [key-reused](./idempotency.md#key-reused) problem shows its message in `<f.Errors>`.

The adapter must build its request in `createRecord` or `updateRecord` before its first
`await`. The adapters of WarpDrive and ember-data do this.

With the request builders, set the header in `@onSubmit`, and put `idempotencyHandler` in the
handlers of the store. The handler keeps the header. It retries a 409 and reads the problems
in the same way as `idempotentAdapter`:

```ts
// app/services/store.ts
import { useLegacyStore } from '@warp-drive/legacy'
import { JSONAPICache } from '@warp-drive/json-api'
import { idempotencyHandler } from '@ember-formwright/warp-drive'

export default useLegacyStore({
  linksMode: true,
  cache: JSONAPICache,
  handlers: [idempotencyHandler],
})
```

```ts
import { recordIdentifierFor } from '@warp-drive/core'
import { createRecord, serializeResources } from '@warp-drive/utilities/json-api'
import type { SaveContext } from '@ember-formwright/ember'

save = async (order: Order, { idempotencyKey }: SaveContext) => {
  const request = createRecord(order)
  // A Structured Field string: the key in double quotes.
  request.headers.set('Idempotency-Key', `"${idempotencyKey}"`)
  request.body = JSON.stringify(serializeResources(this.store.cache, recordIdentifierFor(order)))
  await this.store.request(request)
}
```

## Changesets (ember-changeset)

`@ember-formwright/changeset` edits through an ember-changeset changeset, so the model
changes only on a valid submit. See [Changesets](../going-further/changesets.md).

## Millwork

`@ember-formwright/millwork` edits a Millwork shape. Fields read and write nested paths. Reset
calls `shape.rollback()`. A nested form over a nested shape rolls back only that path. See
[Millwork](../going-further/millwork.md).

## Rolling back

A reset comes from `<f.Reset>`, from `f.state.reset()`, or from the teardown of a form with
unsaved changes. It undoes edits in one of three ways, depending on the adapter.

| Rollback                 | Who undoes it                 | While editing, the model | Reset puts back                                     |
| ------------------------ | ----------------------------- | ------------------------ | --------------------------------------------------- |
| Native (default adapter) | Formwright                    | changes as you type      | the fields' values from first render or last save   |
| WarpDrive                | `record.rollbackAttributes()` | changes as you type      | every attribute's last saved value                  |
| Changeset                | `changeset.rollback()`        | stays as it was          | nothing to put back: reset drops the buffered edits |
| Millwork                 | `shape.rollback()`            | changes as you type      | the value that the shape came from                  |

### Native rollback

With no rollback in the adapter, Formwright keeps its own baseline. Each field records its
value when it first renders, and every successful submit records the saved values again.
Reset writes each changed value back through the adapter.

- It covers only the paths that a field of the form has bound. It does not undo a direct change
  to the model from other code.
- The baseline is shallow. It copies arrays and keeps objects by reference. A field bound to
  `address.city` restores the city. Formwright cannot undo the change when a custom control
  mutates an object in place. Bind the nested paths, or use a nested form.
- Anything else that reads the model sees edits as the user types them. If it must not see
  them, edit through a changeset.

### Changeset rollback

A changeset holds the edits, and the model never gets them. Reset is `changeset.rollback()`,
which drops the pending changes and their validation errors at once. Nothing else that reads
the model ever sees a half-edited value. Use a changeset when an edit must stay private until
it saves. An example is a modal over a list that shows the same record.

Either way, `<f.Reset>` and `f.state.reset()` run `@willReset` and `@didReset` on the form that
they reset. Nested forms reset with their parent. On teardown, a form rolls back but does not run
the hooks.

## real-enums

```bash
npm install @ember-formwright/real-enums @real-enums/core
```

Import `Enum` from `@real-enums/core` (version 2.3.0 or later).

[real-enums](https://ember-workbench.dev/real-enums/) classes work as options with no change. Each
member has a `value` (the key) and a `label`. `@ember-formwright/real-enums` adds filters,
raw-string storage and labels for inline display.

<Example @name="data-real-enums" @title="Options from an enum class" />

| Helper                                  |                                                                    |
| --------------------------------------- | ------------------------------------------------------------------ |
| `enumOptions(Enum, { only?, except? })` | The members, in declaration order, optionally filtered.            |
| `enumValue`                             | `@optionKey` that stores the raw string; pair it with `@storeKey`. |
| `enumLabel(Enum)`                       | `@format` that shows a member's label for a raw value.             |

## Masked input (Maskito)

```bash
npm install @ember-formwright/maskito @maskito/core
```

Or copy the source into your app, so that you can change it
([Copy the source](../getting-started/copy.md)):

```bash
npx ember-formwright add maskito
```

<Example @name="data-maskito" @title="Phone and postal code masks" />

Any Maskito options work as `@mask`, including the generators in `@maskito/kit` for numbers,
dates and times. The model receives the masked text.

For phone numbers, the [`phone` control](../controls/phone.md) in the same package masks by
country and stores E.164.
