# @ember-formwright/idempotency-nest

## 4.5.0

### Patch Changes

- @ember-formwright/idempotency@4.5.0

## 4.4.0

### Patch Changes

- @ember-formwright/idempotency@4.4.0

## 4.3.0

### Patch Changes

- @ember-formwright/idempotency@4.3.0

## 4.2.0

### Patch Changes

- 0a9039c: The homepage and the docs links are now on https://ember-workbench.dev/.
- Updated dependencies [0a9039c]
  - @ember-formwright/idempotency@4.2.0

## 4.1.0

### Minor Changes

- 1ca327e: `@ember-formwright/idempotency-nest` also works on NestJS 11. The peer range of `@nestjs/common` and `@nestjs/core` is `^11.2.0 || ^12.0.0`.
- 1ca327e: Add `@ember-formwright/idempotency-nest`. `IdempotencyModule.forRoot({ store })` adds an interceptor that runs each POST and PATCH of a NestJS 12 app one time. `@Idempotent()` requires a key on a route or a controller. Create the app with `rawBody: true`. The default scope is `req.user`, and the events go to the Nest `Logger`.

### Patch Changes

- Updated dependencies [1ca327e]
- Updated dependencies [1ca327e]
- Updated dependencies [1ca327e]
  - @ember-formwright/idempotency@4.1.0
