# @ember-formwright/json-schema

## 4.5.0

### Patch Changes

- 4604dfa: Fixes for schema forms and for `jsonSchema()`:

  - A list item, a branch or a condition can have an object or a list that the model does not have:
    the model gets an empty value. Before, the render threw an error.
  - A `$ref` to `$defs` works inside an `if`, a `oneOf` branch and a rule.
  - A condition on a value of a nested object follows that value.
  - A new list item gets the defaults of its fields, at each level, as its own copy. The form does
    not change a `default` of the schema.
  - A `oneOf` shows the `properties` that are next to it in the same schema.
  - A failed `oneOf` or `anyOf` reports the errors of the branch that the `const` or the type of the
    value is for, and each list item has its own branch.
  - The errors of draft-07 `dependencies` are on their fields. `allOf` keeps the dependents of each
    part.
  - A condition does not show a field that `hidden` hides.
  - `SchemaForm` validates with the current `@schema` and `@validator`.

- Updated dependencies [bf501d2]
- Updated dependencies [ada0b91]
  - @ember-formwright/ember@4.5.0

## 4.4.0

### Patch Changes

- Updated dependencies [6fc0275]
  - @ember-formwright/ember@4.4.0

## 4.3.0

### Patch Changes

- @ember-formwright/ember@4.3.0

## 4.2.0

### Minor Changes

- b77da3a: Add `@ember-formwright/json-schema`. `jsonSchema(schema, options)` gives a Standard Schema validator from a JSON Schema (2020-12 or draft-07), for a form's `@validator`. Each failed rule gives one error on the path of its field, with a message from the package catalog (`@ember-formwright/json-schema/messages`). A failed `oneOf` or `anyOf` keeps the errors of the closest branch only. With `context`, the app's translator translates the messages. It uses no `eval`, so it works under a strict Content Security Policy.
- b77da3a: Add `hasControl(name)`, which tells if a control is registered and never throws. `@ember-formwright/json-schema` adds `fieldsOf(schema, { hints })`, which gives one descriptor for each property of a JSON Schema: its label, its control names (best first), its options, and the fields of an object or a list item. `pickControl(names)` takes the first registered name, so an app with Joinery gets Joinery's `switch`, `date-picker` and `combobox`. `x-formwright` in the schema, and `hints` by path, set the control, label, hint, placeholder, order and hidden state of a field.
- 87f319d: Add `<SchemaForm>` and `<SchemaFields>`. `<SchemaForm @schema @model>` renders a complete form from a JSON Schema: a field for each property, with the control of its type, a nested form for each object, an `f.List` for each array of objects, and the schema as the validator. With no `@model`, it makes one from the `default` of each field. `<SchemaFields @form={{f}} @schema>` renders only the fields, inside a form that the app owns. A block field, `<s.Field @for="address">`, replaces the generated field at its path. Each `f.List` item also yields `List`. Test support adds `SchemaFormHarness`, which finds a field by its full path (`address.city`, `lines.0.sku`) and picks the harness of its control.
- 75c2e91: Schema forms follow the logic of the schema as the user types. `if`/`then`/`else` (also inside `allOf`), `dependentRequired`, `dependentSchemas` and draft-07 `dependencies` show and hide fields and change the required marks. A `oneOf` or `anyOf` of objects renders the fields of one branch: a `const` discriminator picks the branch from the value, else a branch picker (a control from the control map) picks it. `x-formwright.rule` shows, hides, enables or disables a field when the value at a path matches a schema. `activeFields`, `logicOf` and `matches` are exported. Labels keep acronyms in capitals (`US`, `IBAN`).

### Patch Changes

- Updated dependencies [0a9039c]
- Updated dependencies [e2b93de]
- Updated dependencies [b77da3a]
- Updated dependencies [87f319d]
  - @ember-formwright/ember@4.2.0
