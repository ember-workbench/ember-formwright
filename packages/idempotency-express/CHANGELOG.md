# @ember-formwright/idempotency-express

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

- 1ca327e: `@ember-formwright/idempotency-express` also works on Express 4. The peer range is `^4.22.0 || ^5.0.0`. Express 4 does not catch the rejection of an async handler. Give the error to `next(error)`, so that the 5xx of the error handler deletes the record.
- 1ca327e: Add `@ember-formwright/idempotency-express`. `app.use(idempotency({ store }))` runs each POST and PATCH of an Express 5 app one time. Mount it before the body parsers: it reads the raw body, then gives the same bytes to `express.json()`, multer and the handler. The default scope is `req.user`.

### Patch Changes

- Updated dependencies [1ca327e]
- Updated dependencies [1ca327e]
- Updated dependencies [1ca327e]
  - @ember-formwright/idempotency@4.1.0
