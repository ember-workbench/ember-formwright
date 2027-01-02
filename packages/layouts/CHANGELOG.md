# @ember-formwright/layouts

## 4.5.0

### Patch Changes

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

### Patch Changes

- 0a9039c: The homepage and the docs links are now on https://ember-workbench.dev/.
- Updated dependencies [0a9039c]
- Updated dependencies [e2b93de]
- Updated dependencies [b77da3a]
- Updated dependencies [87f319d]
  - @ember-formwright/ember@4.2.0

## 4.1.0

### Patch Changes

- Updated dependencies [af82ccc]
- Updated dependencies [1ca327e]
  - @ember-formwright/ember@4.1.0

## 4.0.1

### Patch Changes

- 4123c2f: Publish through OIDC trusted publishing only, with the Ember Workbench release kit. Each version from this release on has npm provenance.
- Updated dependencies [4123c2f]
  - @ember-formwright/ember@4.0.1

## 4.0.0

### Patch Changes

- @ember-formwright/ember@4.0.0

## 3.0.0

### Patch Changes

- 5728ade: Doc comments on each control's signature, `formatSize`, `nativeDateLibrary`, `FormatOptions`, `EnumMember`, `EnumOptionsFilter` and the harness members that had none, which now show in editors and in the API reference at https://joegaudet.com/ember-formwright/api/. `@ember-formwright/layouts` now exports `ActionsSignature`, the type of the `Actions` bar.
- 2594248: The `checkbox-after` layout shows the checkbox before its label again. The core theme moved the
  control after the label, and the layout reset only the label's order.
- Updated dependencies [28aa7fd]
- Updated dependencies [be8b3df]
  - @ember-formwright/ember@3.0.0

## 2.0.1

### Patch Changes

- Updated dependencies [194ca7f]
  - @ember-formwright/ember@2.0.1

## 2.0.0

### Patch Changes

- Updated dependencies [332f045]
- Updated dependencies [199233b]
  - @ember-formwright/ember@2.0.0

## 1.3.0

### Minor Changes

- aad9026: Pluggable field layouts. `@layout` on a `Form` (inherited by nested forms) or a `Field` takes
  a registered name or a component; `registerLayout` and `setDefaultLayout` work like
  `registerControl` and `setDefaultAdapter`. A layout receives pre-wired parts (`Label`, `Hint`,
  `Control`, `Errors`, `Group`) and read-only field state, and places them inside the field's
  `div.fw-field`. The default layout renders the same markup as before.

  New package, `@ember-formwright/layouts`: `horizontal`, `compact` and `checkbox-after` layouts
  with their CSS, and an `Actions` bar with `left` and `right` slots.

### Patch Changes

- Updated dependencies [aad9026]
- Updated dependencies [abc6560]
  - @ember-formwright/ember@1.3.0
