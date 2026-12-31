---
'@ember-formwright/json-schema': minor
---

An optional field that the user clears is valid. The form then holds `null` or an empty text, and
before, `jsonSchema()` and `SchemaForm` did not accept it.

- Where the schema does not accept `null` or an empty text, an optional property with that value
  counts as absent. A schema that permits `null` keeps it. A required field keeps its error.
- A cleared property turns on no `dependentRequired`, `dependentSchemas` or `dependencies`.
- The conditions and the branch picker of a schema form read a cleared field in the same way.
- The `value` that `jsonSchema()` gives has no cleared fields. The model does not change.
