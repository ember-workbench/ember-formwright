---
'@ember-formwright/json-schema': patch
---

Fixes for schema forms and for `jsonSchema()`:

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
