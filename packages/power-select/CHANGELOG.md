# @ember-formwright/power-select

## 4.5.0

### Patch Changes

- Updated dependencies [bf501d2]
- Updated dependencies [ada0b91]
  - @ember-formwright/ember@4.5.0
  - @ember-formwright/test-support@4.5.0

## 4.4.0

### Patch Changes

- Updated dependencies [6fc0275]
  - @ember-formwright/ember@4.4.0
  - @ember-formwright/test-support@4.4.0

## 4.3.0

### Patch Changes

- Updated dependencies [b530af8]
  - @ember-formwright/test-support@4.3.0
  - @ember-formwright/ember@4.3.0

## 4.2.0

### Patch Changes

- 0a9039c: The homepage and the docs links are now on https://ember-workbench.dev/.
- Updated dependencies [0a9039c]
- Updated dependencies [e2b93de]
- Updated dependencies [b77da3a]
- Updated dependencies [87f319d]
  - @ember-formwright/ember@4.2.0
  - @ember-formwright/test-support@4.2.0

## 4.1.0

### Patch Changes

- Updated dependencies [af82ccc]
- Updated dependencies [1ca327e]
  - @ember-formwright/ember@4.1.0
  - @ember-formwright/test-support@4.1.0

## 4.0.1

### Patch Changes

- 4123c2f: Publish through OIDC trusted publishing only, with the Ember Workbench release kit. Each version from this release on has npm provenance.
- Updated dependencies [4123c2f]
  - @ember-formwright/ember@4.0.1
  - @ember-formwright/test-support@4.0.1

## 4.0.0

### Patch Changes

- Updated dependencies [3f8a53f]
  - @ember-formwright/test-support@4.0.0
  - @ember-formwright/ember@4.0.0

## 3.0.0

### Patch Changes

- 5728ade: Doc comments on each control's signature, `formatSize`, `nativeDateLibrary`, `FormatOptions`, `EnumMember`, `EnumOptionsFilter` and the harness members that had none, which now show in editors and in the API reference at https://joegaudet.com/ember-formwright/api/. `@ember-formwright/layouts` now exports `ActionsSignature`, the type of the `Actions` bar.
- Updated dependencies [28aa7fd]
- Updated dependencies [be8b3df]
  - @ember-formwright/ember@3.0.0
  - @ember-formwright/test-support@3.0.0

## 2.0.1

### Patch Changes

- Updated dependencies [194ca7f]
  - @ember-formwright/ember@2.0.1
  - @ember-formwright/test-support@2.0.1

## 2.0.0

### Major Changes

- 199233b: Fields type their control against their path. `@control` must be a control that stores what the
  path holds, and a field takes only its control's args, typed for that path. `ControlSignature`
  is split into the wiring every control gets and its own args, and registered names are declared
  in `FormwrightControls` (or `FormwrightChoiceControls<T>`, for controls whose value follows the
  path). The add-ons declare their default names. See MIGRATION.md.

### Patch Changes

- Updated dependencies [332f045]
- Updated dependencies [199233b]
  - @ember-formwright/ember@2.0.0
  - @ember-formwright/test-support@2.0.0

## 1.3.0

### Minor Changes

- abc6560: New package, `@ember-formwright/power-select`: `@control="power-select"` and
  `@control="power-select-multiple"` on ember-power-select 9, with search, async options, a
  `PowerSelectHarness` (`@ember-formwright/power-select/test-support`) and theme hooks.

  In the core, inline and confirm modes now focus the element carrying the field's id, so
  controls whose focusable element isn't an input (a power-select trigger) get focus. Controls
  receive `@callout` when they render inside a callout popover. An inline field whose object
  value isn't among its options shows the value's label instead of `[object Object]`.

### Patch Changes

- Updated dependencies [aad9026]
- Updated dependencies [abc6560]
  - @ember-formwright/ember@1.3.0
  - @ember-formwright/test-support@1.3.0
