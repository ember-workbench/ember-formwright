# @ember-formwright/json-schema

Formwright forms from a JSON Schema (2020-12 or draft-07).

```ts
import { jsonSchema } from '@ember-formwright/json-schema'
```

```hbs
<Form @model={{this.signup}} @validator={{jsonSchema this.schema}} as |f|>
  <f.Field @for='email' @control='email' @label='Email' />
</Form>
```

`jsonSchema(schema, options)` gives a Standard Schema validator. Each failed rule gives one error,
on the path of its field. It uses no `eval`, so it works under a strict Content Security Policy.

Docs: [ember-workbench.dev/formwright](https://ember-workbench.dev/formwright/).
