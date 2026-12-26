# @ember-formwright/idempotency-koa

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

- 1ca327e: `@ember-formwright/idempotency-koa` also works on Koa 2. The peer range is `^2.16.0 || ^3.0.0`.
- 1ca327e: Add `@ember-formwright/idempotency-koa`. `app.use(idempotency({ store }))` runs each POST and PATCH of a Koa 3 app one time. Mount it before the body parser: it reads the raw body, then gives the same bytes to the parser and the handler. It saves `ctx.body` as Koa sends it, also a stream. The default scope is `ctx.state.user`.

### Patch Changes

- Updated dependencies [1ca327e]
- Updated dependencies [1ca327e]
- Updated dependencies [1ca327e]
  - @ember-formwright/idempotency@4.1.0
