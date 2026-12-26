# Schema forms

`@ember-formwright/json-schema` makes a complete form from a JSON Schema. Use it when the
schema already exists: from your API, from an OpenAPI document, or from
[Millwork](https://ember-workbench.dev/millwork/). The schema gives the fields, the controls, the
labels and the validation.

```sh
pnpm add @ember-formwright/json-schema
```

Or copy the source into your app, so that you can change it
([Copy the source](../getting-started/copy.md)):

```sh
npx ember-formwright add schema-form
```

<Example @name="schema-form" @title="A form from a JSON Schema" />

## What the schema gives

| Schema                               | Control                                                         |
| ------------------------------------ | --------------------------------------------------------------- |
| `type: "string"`                     | `input`; `textarea` when `maxLength` is over 200                |
| `format: "email"`, `"uri"`, `"date"` | `email`, `url`, `date-picker` (else `date`)                     |
| `format: "date-time"`, `"time"`      | `datetime`, `time`                                              |
| `type: "number"` or `"integer"`      | `number`; `slider` for a range of 20 steps or fewer             |
| `type: "boolean"`                    | `switch` (else `checkbox`)                                      |
| `enum`                               | `radio` for 4 values or fewer, `select` for 15, then `combobox` |
| `type: "object"`                     | a [nested form](../building-forms/nested-forms.md)              |
| `type: "array"` of objects           | a [list](../building-forms/lists.md)                            |
| `required`                           | the required mark                                               |
| `title`                              | the label; with no title, the key in sentence case              |

Each kind has a list of control names. The first name that is registered wins. So when you
register Joinery's controls, a boolean gets Joinery's `switch`. With no Joinery, the core
`checkbox` renders. When no name is registered, the field uses `input` and warns in development.

`$ref` to `#/$defs/...` and `allOf` resolve before the fields are made.

## Validation

The schema is the validator. `SchemaForm` runs `jsonSchema(schema)` on submit, and each error
shows on its field. The validator uses `@cfworker/json-schema`, so it runs with no `eval`, also
under a strict Content Security Policy. It reads drafts 2020-12 and 07.

Use `jsonSchema()` alone in any `<Form>`, as a validator:

```ts
import { jsonSchema } from '@ember-formwright/json-schema'

const validator = jsonSchema(userSchema)
```

When the user clears a field, its control stores `null` or an empty text. An optional field is
then valid, also when the schema does not permit that value: the validator reads it as absent. A
required field keeps its error.

The model still has the `null` or the empty text when `@onSubmit` runs. If your server does not
accept them, send the `value` that the validator gives. It has no cleared fields:

```ts
const save = async (model: object) => {
  const result = await validator['~standard'].validate(model)
  if (!result.issues) await send(result.value)
}
```

To add rules of your own, pass `@validator`. `SchemaForm` runs both and merges their errors.

## The arguments

| Argument      | What it does                                                 |
| ------------- | ------------------------------------------------------------ |
| `@schema`     | The JSON Schema of the model.                                |
| `@model`      | The object to edit. With none, a new one from the defaults.  |
| `@hints`      | [Hints](./hints-and-overrides.md) by path.                   |
| `@validator`  | A second validator. Its errors merge with the schema errors. |
| `@onSubmit`   | Saves the model, as on `<Form>`.                             |
| `@submitText` | The text of the submit button.                               |
| `@noSubmit`   | No submit button: yield your own.                            |

`@name`, `@didSubmit`, `@failedSubmit`, `@didNotSubmit`, `@disabled` and `@readonly` pass to
the `<Form>`.

## Inside your own form

`SchemaFields` renders the fields of a schema inside a `<Form>` that you write. Give it the
form:

```gts
<Form @model={{@user}} @validator={{validator}} as |f|>
  <f.Field @for="avatar" @control="file" />
  <SchemaFields @form={{f}} @schema={{userSchema}} />
  <f.Submit />
</Form>
```

## Test a schema form

`SchemaFormHarness` finds each field by its path, with the harness of its control:

```ts
const ui = new SchemaFormHarness()
await ui.field('name').fillIn('Ada')
await ui.list('contacts').add()
await ui.submit()
assert.deepEqual(ui.errorsAt('email'), ['Enter a valid email address'])
```
