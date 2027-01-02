# @ember-formwright/idempotency-fastify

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

- 1ca327e: `@ember-formwright/idempotency-fastify` also works on Fastify 4. The peer range is `^4.29.0 || ^5.0.0`. The plugin meta accepts `4.x || 5.x`, so Fastify 4 registers the plugin.
- 1ca327e: Add `@ember-formwright/idempotency-fastify`. `await app.register(idempotency, { store })` runs each POST and PATCH of a Fastify 5 app one time. The plugin adds `preParsing` and `preHandler` hooks to each route after it, and saves the payload in `onSend`. The body parsers and `@fastify/multipart` need no change. The default scope is `request.user`, and the events go to `app.log`.

### Patch Changes

- Updated dependencies [1ca327e]
- Updated dependencies [1ca327e]
- Updated dependencies [1ca327e]
  - @ember-formwright/idempotency@4.1.0
