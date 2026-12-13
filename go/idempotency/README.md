# idempotency for Go

The server part of idempotent submits, for Go. A POST or a PATCH with an `Idempotency-Key`
header runs one time. A retry with the same key and the same body gets the first response
again, with the header `Idempotent-Replayed: true`. The module follows the IETF draft
[draft-ietf-httpapi-idempotency-key-header-09](https://datatracker.ietf.org/doc/html/draft-ietf-httpapi-idempotency-key-header-09)
and version 1 of the protocol in `protocol/` of this repository.

The module has these packages:

| Package                                                                 | Contents                                                                      |
| ----------------------------------------------------------------------- | ----------------------------------------------------------------------------- |
| `github.com/ember-workbench/ember-formwright/go/idempotency`            | The engine, the net/http middleware, the `Store` interface, the memory store. |
| `github.com/ember-workbench/ember-formwright/go/idempotency/gin`        | The middleware for Gin (package `ginidem`).                                   |
| `github.com/ember-workbench/ember-formwright/go/idempotency/echo`       | The middleware for Echo v5 (package `echoidem`).                              |
| `github.com/ember-workbench/ember-formwright/go/idempotency/echo4`      | The middleware for Echo v4 (package `echoidem`).                              |
| `github.com/ember-workbench/ember-formwright/go/idempotency/redisstore` | A store on Redis, with go-redis v9.                                           |
| `github.com/ember-workbench/ember-formwright/go/idempotency/sqlstore`   | A store on `database/sql`, for Postgres and SQLite.                           |
| `github.com/ember-workbench/ember-formwright/go/idempotency/storetest`  | The shared test suite of a store. Run it on a store of your own.              |

## Install

The module needs Go 1.26 or later. CI tests it on Go 1.26 and Go 1.27 (see Tests).

```bash
go get github.com/ember-workbench/ember-formwright/go/idempotency
```

Your build gets Gin, Echo or go-redis only when you import the sub-package that uses it.

## Set up net/http

Wrap the handler. Put a middleware that recovers from a panic in front of it. With no such
middleware, net/http closes the connection on a panic.

```go
import "github.com/ember-workbench/ember-formwright/go/idempotency"

options := idempotency.Options{
	Store:    idempotency.NewMemoryStore(),
	Scope:    func(r *http.Request) string { return r.Header.Get("X-User") },
	Required: idempotency.RequirePaths("/payments"),
}
// recoverer answers 500 for a panic, for example middleware.Recoverer of chi.
app := recoverer(idempotency.Middleware(options)(handler))
log.Fatal(http.ListenAndServe(":8080", app))
```

`Middleware` returns a `func(http.Handler) http.Handler`, so chi and other routers on net/http
can use it with `r.Use`. A panic of the handler releases the record, then the panic goes on.

## Set up Gin

Put `gin.Recovery` in front of the middleware. The default scope is the user that
`gin.BasicAuth` sets.

```go
import (
	"github.com/gin-gonic/gin"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
	ginidem "github.com/ember-workbench/ember-formwright/go/idempotency/gin"
)

r := gin.New()
r.Use(gin.Recovery(), ginidem.New(ginidem.Options{
	Store:    idempotency.NewMemoryStore(),
	Scope:    func(c *gin.Context) string { return c.GetHeader("X-User") },
	Required: idempotency.RequirePaths("/payments"),
}))
```

A panic of the handler releases the record. Then `gin.Recovery` answers 500.

## Set up Echo

Put `middleware.Recover` in front of the middleware. Give `e.Logger` to use the logger of Echo.

```go
import (
	"github.com/labstack/echo/v5"
	"github.com/labstack/echo/v5/middleware"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
	echoidem "github.com/ember-workbench/ember-formwright/go/idempotency/echo"
)

e := echo.New()
e.Use(middleware.Recover(), echoidem.New(echoidem.Options{
	Store:    idempotency.NewMemoryStore(),
	Scope:    func(c *echo.Context) string { return c.Request().Header.Get("X-User") },
	Required: idempotency.RequirePaths("/payments"),
	Logger:   e.Logger,
}))
```

A handler that returns an error releases the record. The error then goes to the HTTP error
handler of Echo, so a retry runs the handler again. This is also true for an `*echo.HTTPError`.
To save an error response, for example a 422, write it with `c.JSON` and return `nil`.

For Echo v4, import `github.com/ember-workbench/ember-formwright/go/idempotency/echo4`. Its `Scope`
takes an `echo.Context`. The logger of Echo v4 is not a `slog` logger. Give a `*slog.Logger`
of your own, or keep the default.

## What the middleware does

| Request                                     | Answer                                                    |
| ------------------------------------------- | --------------------------------------------------------- |
| A new key                                   | The handler runs. The middleware saves its response.      |
| The same key and body, after the first one  | The saved response, with `Idempotent-Replayed: true`.     |
| The same key and body, during the first one | 409 `in-progress`, with `Retry-After: 1`.                 |
| The same key and another body               | 422 `key-reused`.                                         |
| No key, on a route that `Required` names    | 400 `missing-key`.                                        |
| A key out of the format                     | 400 `invalid-key`.                                        |
| A 5xx, 408, 425 or 429 of the handler       | The middleware deletes the record, so a retry runs again. |

Each error is an RFC 9457 problem (`application/problem+json`). A key is 16 to 255 characters
from `A-Z`, `a-z`, `0-9`, `.`, `_`, `:` and `-`. The middleware joins the key with the scope,
the method and the path. So two users with one key get two records.

The middleware keeps the response in memory until the handler stops. Then it saves the record
and sends the response. A handler that calls `Flush` streams its response. The client can
then get the response before the middleware saves the record.

The path and the query string come from the request line as the client sent them. So a
percent-encoded path stays encoded.

## Options

The three middlewares have the same options. Only `Scope` takes the request type of the
framework. A zero value gives the default.

| Option             | Default                                     | Meaning                                                 |
| ------------------ | ------------------------------------------- | ------------------------------------------------------- |
| `Store`            | (none, required)                            | The place that keeps the records.                       |
| `Scope`            | a hash of `Authorization`, else `anonymous` | The principal of a request, for example a user id.      |
| `Methods`          | `POST`, `PATCH`                             | The methods to protect.                                 |
| `Required`         | none                                        | `RequireAll()`, `RequirePaths(...)`, or a function.     |
| `TTL`              | 24 hours                                    | How long a saved response stays.                        |
| `LockTimeout`      | 60 seconds                                  | How long a request in flight holds its key.             |
| `SaveServerErrors` | `false`                                     | Save a 5xx response too.                                |
| `MaxBodyBytes`     | 10 MiB                                      | A bigger request passes with no protection.             |
| `MaxResponseBytes` | 1 MiB                                       | A bigger response is replayed with an empty body.       |
| `SaveHeaders`      | none                                        | More response headers to save. Never `Set-Cookie`.      |
| `OnEvent`          | one log line for each event                 | Gets each event, for logs and metrics.                  |
| `Logger`           | `slog.Default()`                            | Gets the default event lines and the errors of a store. |

The default `OnEvent` writes each event at the debug level. It writes `too-large` and
`anonymous-scope` at the warn level. It reports `anonymous-scope` one time for each middleware.

The events are `claimed`, `saved`, `released`, `replayed`, `in-progress`, `key-reused`,
`missing-key`, `invalid-key`, `too-large` and `anonymous-scope`. Each `Event` has the method,
the path, the store key and the time since the start of the request.

A store error before the handler gives a 500. In Echo, the middleware returns the error. A
store error after the handler goes to `Logger` at the error level. The client still gets the
response of the handler.

## Stores

All stores keep the same records. So the engines of other languages can share a Redis or a
SQL store with a Go app.

### Memory

`idempotency.NewMemoryStore()` keeps the records in the process. Use it for one process only.
It deletes the expired records during a claim, at most one time each second.

### Redis

```go
import (
	"github.com/redis/go-redis/v9"

	"github.com/ember-workbench/ember-formwright/go/idempotency/redisstore"
)

options, err := redis.ParseURL(os.Getenv("REDIS_URL"))
if err != nil {
	log.Fatal(err)
}
store := redisstore.New(redis.NewClient(options), redisstore.Options{})
```

`New` takes a `redis.UniversalClient`, so a cluster client or a sentinel client also works.
Each record is one key, `idempotency:<store key>`. Set `Prefix` to change `idempotency:`.
Redis deletes a record when it expires.

### SQL

The store uses `database/sql`. Use the pgx driver for Postgres. Use a SQLite driver, for example
`modernc.org/sqlite`, for SQLite. MySQL is not supported.

```go
import (
	"database/sql"

	_ "github.com/jackc/pgx/v5/stdlib"

	"github.com/ember-workbench/ember-formwright/go/idempotency/sqlstore"
)

db, err := sql.Open("pgx", os.Getenv("DATABASE_URL"))
if err != nil {
	log.Fatal(err)
}
store := sqlstore.New(db, sqlstore.Options{Dialect: sqlstore.Postgres})
if err := store.Migrate(ctx); err != nil {
	log.Fatal(err)
}
```

The store keeps each record in one row of the table `idempotency_records`. `Migrate` creates the
table and its index when they are missing. To use your own migrations, copy
`sqlstore/schema/postgres.sql` or `sqlstore/schema/sqlite.sql`. `sqlstore.Schema(dialect)`
returns the same SQL.

The store uses the clock of the app server, not the clock of the database. Keep the clocks of
your servers correct. A claim ignores an expired row, but the row stays in the table. Call
`store.DeleteExpired(ctx)` from a job to delete the expired rows.

### A store of your own

Implement `idempotency.Store`: `Claim`, `Complete` and `Release`. Then run the shared suite on
it in a test:

```go
func TestMyStore(t *testing.T) {
	storetest.Run(t, func(t *testing.T) storetest.Harness {
		return storetest.Harness{Store: newMyStore(t)}
	})
}
```

The suite runs 50 claims of one key at the same time. Exactly one claim must win.

## A middleware of your own

`idempotency.Engine` has no framework. Call `Begin` before the handler. It returns `Pass`,
`Respond` (a replay or a problem) or `Proceed`. For `Proceed`, run the handler with
`ServeProceed`. It calls `Finish` with the response, or `Abort` on a panic or an error. The Gin
and Echo packages show how.

## Tests

`go test ./...` runs the vectors of the protocol, the engine, the middlewares and the stores.
The Redis and Postgres tests run only when `FW_IDEM_REDIS_URL` and `FW_IDEM_POSTGRES_URL` are
set. `CI.md` has the commands. The conformance apps are in `internal/conformance`: net/http,
Gin, Echo v5 and Echo v4, and net/http with the Redis store and with the SQL store.

CI runs the checks, the tests and each conformance app on two lanes. The lanes come from
`protocol/support.json` of the repository:

| Lane       | Go   | Gin, Echo v5, Echo v4, go-redis |
| ---------- | ---- | ------------------------------- |
| `newest`   | 1.27 | the versions in `go.mod`        |
| `previous` | 1.26 | the versions in `go.mod`        |

The plan: [Idempotent submits](https://ember-workbench.dev/formwright/docs/prd/2026-12-04-idempotent-submits/).
