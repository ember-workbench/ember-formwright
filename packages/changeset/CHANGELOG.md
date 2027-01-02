# @ember-formwright/changeset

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

- be8b3df: Type checks in package source use `@sindresorhus/is` (`isString`, `isFunction`, …) instead of `typeof`, and a lint rule keeps it that way. `@sindresorhus/is` is a new runtime dependency. `isNumber` rejects `NaN`, so a `NaN` reaching a numeric check now takes the non-number branch.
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

### Patch Changes

- Updated dependencies [aad9026]
- Updated dependencies [abc6560]
  - @ember-formwright/ember@1.3.0

## 1.2.0

### Patch Changes

- Updated dependencies [795950d]
  - @ember-formwright/ember@1.2.0

## 1.1.0

### Minor Changes

- 6e9af3d: New package: `@ember-formwright/changeset`. `changesetAdapter` lets a form edit through an
  ember-changeset changeset (edits stay buffered until a valid submit, reset calls
  `changeset.rollback()`, nested forms save when dirty), and `changesetValidator` runs the
  changeset's validations as the form's `@validator`.

### Patch Changes

- Updated dependencies [b1b17bc]
- Updated dependencies [7d49917]
  - @ember-formwright/ember@1.1.0
