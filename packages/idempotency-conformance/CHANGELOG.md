# @ember-formwright/idempotency-conformance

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

- 1ca327e: Add `@ember-formwright/idempotency-conformance`, the HTTP conformance suite of the idempotency middlewares: 38 cases in two profiles, the reference app, and the `servers.d` runner behind `pnpm conformance`. `--bench` measures the time that a middleware adds.
- 1ca327e: Add the parts that the Node.js middlewares share. `readNodeBody` reads the raw body and puts it back on the stream. `captureNodeResponse` saves what the handler writes, and `writeNodeResponse` writes a saved response. `logEvents(logger)` sends each event to the logger of a framework, and `userId(user)` reads the id of a user. The engine adds `protects(method)`, `maxBodyBytes`, `maxResponseBytes`, and `required` on a request. The conformance package exports `fetchRequest` and `sendResponse` for an app on a Node.js framework.

### Patch Changes

- 1ca327e: Add `RedisStore` and `SqlStore` to `@ember-formwright/idempotency`, for an app with more than one process. `RedisStore` takes a node-redis or an ioredis client. A claim is one `SET` with `NX` and `PX`, and a Lua script compares the token. `SqlStore` takes a `pg` pool for PostgreSQL or a `mysql2/promise` pool for MySQL. `sqlSchema()` gives the SQL of the table, and `createTable()` runs it. `deleteExpired()` deletes the expired rows. The package still has no runtime dependency: you make the client. The Redis records and the PostgreSQL table are the same as in the Go, Ruby and C# stores.

  `@ember-formwright/idempotency-conformance`: the bench limit is now 5 ms for an app whose entry requires a Redis or a SQL URL, and 2 ms for each other app. `--bench-limit` still sets one limit for each app. Between two profiles, the runner now waits until each process of the app exits and the port is closed. It does not start an app when another process answers on its port.

- Updated dependencies [1ca327e]
- Updated dependencies [1ca327e]
- Updated dependencies [1ca327e]
  - @ember-formwright/idempotency@4.1.0
