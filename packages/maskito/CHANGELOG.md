# @ember-formwright/maskito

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

- 5db314e: A `phone` control, from the new `@ember-formwright/maskito/phone` entry point: a `type="tel"`
  input masked per country by `@maskito/phone` and libphonenumber-js. It stores E.164
  (`+12125550123`) or `null`, and shows the number formatted. `field.Control` takes `@country`,
  `@strict`, `@national` and `@metadata`. `isValidPhone` checks a number in a validator, and
  `formatPhone` shows one in inline forms. `PhoneHarness` drives it in tests, from
  `@ember-formwright/maskito/test-support`. `@maskito/kit`, `@maskito/phone` and
  `libphonenumber-js` are optional peers: only the phone entry point needs them.

### Patch Changes

- Updated dependencies [aad9026]
- Updated dependencies [abc6560]
  - @ember-formwright/ember@1.3.0
  - @ember-formwright/test-support@1.3.0

## 1.2.0

### Patch Changes

- Updated dependencies [795950d]
  - @ember-formwright/ember@1.2.0

## 1.1.0

### Patch Changes

- Updated dependencies [b1b17bc]
- Updated dependencies [7d49917]
  - @ember-formwright/ember@1.1.0

## 1.0.0

### Major Changes

- a2ca3a6: Formwright 1.0: the successor to ember-foxy-forms, rebuilt as a v2 TypeScript addon for Ember
  6.12 LTS and 7. See MIGRATION.md for moving from ember-foxy-forms.

### Patch Changes

- Updated dependencies [a2ca3a6]
  - @ember-formwright/ember@1.0.0
