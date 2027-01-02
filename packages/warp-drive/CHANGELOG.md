# @ember-formwright/warp-drive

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

### Minor Changes

- 1ca327e: Send the Idempotency-Key of a form save. `warpDriveAdapter` gives the key to `record.save({ adapterOptions: { idempotencyKey } })`. `idempotentAdapter(JSONAPIAdapter)` makes a legacy adapter send it as the `Idempotency-Key` header. `idempotencyHandler` is a request handler for the request builders: it keeps the header that `@onSubmit` sets. Both retry a 409 `in-progress` after `Retry-After`, 3 times at most, and throw each problem of the protocol as an `IdempotencyError`, so a 422 `key-reused` shows its message in `<f.Errors>`.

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
