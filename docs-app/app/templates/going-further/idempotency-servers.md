# Idempotency middlewares

The form sends an `Idempotency-Key` with each save (see [Idempotent submits](./idempotency.md)).
A middleware on the server uses the key. It runs the first request with a key one time and saves
the response. A retry with the same key and the same body gets the saved response, with the
header `Idempotent-Replayed: true`. The handler does not run again.

Each middleware follows the
[Idempotency Protocol](https://ember-workbench.dev/formwright/docs/prd/2026-12-04-idempotency-protocol/index.html).
Each one passes the same conformance suite of 38 HTTP cases. CI tests each middleware on the two
newest major versions of its framework and of its language.

## Choose a middleware

| Language   | Frameworks                                              | Package                                                                   | Stores                                    |
| ---------- | ------------------------------------------------------- | ------------------------------------------------------------------------- | ----------------------------------------- |
| TypeScript | Hono, Next.js, Express, Koa, Fastify, NestJS, Bun, Deno | `@ember-formwright/idempotency`, and one package for each other framework | Memory, Redis, PostgreSQL, MySQL          |
| Ruby       | Rails, and each Rack app (Sinatra, Hanami, Roda)        | gem `formwright-idempotency`                                              | Memory, Redis, Active Record              |
| Python     | Django, FastAPI, Starlette, Flask                       | `formwright-idempotency` on PyPI                                          | Memory, Redis, SQLAlchemy, the Django ORM |
| PHP        | Laravel, Symfony                                        | `formwright/idempotency-laravel`, `formwright/idempotency-symfony`        | Memory, Redis, a database table           |
| Java       | Spring Boot                                             | `com.joegaudet.formwright:formwright-idempotency-spring-boot-starter`     | Memory, Redis, JDBC                       |
| C#         | ASP.NET Core                                            | `Formwright.Idempotency` on NuGet                                         | Memory, Redis, Entity Framework Core      |
| Go         | net/http, Gin, Echo                                     | `github.com/ember-workbench/ember-formwright/go/idempotency`                    | Memory, Redis, PostgreSQL and SQLite      |

Use a memory store for tests and for an app with one process. A second process does not see the
records of a memory store. So with more than one process or server, use a Redis store or a SQL
store.

The README of each package gives all of its options and stores:
[TypeScript](https://github.com/ember-workbench/ember-formwright/tree/main/packages/idempotency),
[Ruby](https://github.com/ember-workbench/ember-formwright/tree/main/ruby/formwright-idempotency),
[Python](https://github.com/ember-workbench/ember-formwright/tree/main/python/formwright-idempotency),
[Laravel](https://github.com/ember-workbench/ember-formwright/tree/main/php/formwright-idempotency-laravel),
[Symfony](https://github.com/ember-workbench/ember-formwright/tree/main/php/formwright-idempotency-symfony),
[Spring Boot](https://github.com/ember-workbench/ember-formwright/tree/main/java/formwright-idempotency-spring-boot-starter),
[ASP.NET Core](https://github.com/ember-workbench/ember-formwright/tree/main/dotnet/src/Formwright.Idempotency)
and [Go](https://github.com/ember-workbench/ember-formwright/tree/main/go/idempotency).

## TypeScript

Hono and the Fetch API use `@ember-formwright/idempotency`. Each other framework has its own
package. The stores are in `@ember-formwright/idempotency` (see
[Stores in TypeScript](#stores-in-typescript)).

```bash
npm install @ember-formwright/idempotency
```

### Hono

```ts
import { Hono } from 'hono'
import { MemoryStore, idempotency } from '@ember-formwright/idempotency'

const app = new Hono()
app.use('*', idempotency({ store: new MemoryStore(), required: ['/payments'] }))
```

### Bun, Deno and Cloudflare Workers

Wrap the `fetch` handler:

```ts
import { MemoryStore, withIdempotency } from '@ember-formwright/idempotency'

export default {
  fetch: withIdempotency(app.fetch, { store: new MemoryStore(), required: ['/payments'] }),
}
```

### Express

Mount the middleware after the authentication middleware, and before the body parsers:

```ts
import express from 'express'
import { MemoryStore, idempotency } from '@ember-formwright/idempotency-express'

const app = express()
app.use(passport.session())
app.use(idempotency({ store: new MemoryStore(), required: ['/payments'] }))
app.use(express.json())
```

Koa is the same: `app.use(idempotency({ store }))` from `@ember-formwright/idempotency-koa`,
before the body parser.

### Fastify

Register the plugin with `await`, before the routes:

```ts
import Fastify from 'fastify'
import { MemoryStore, idempotency } from '@ember-formwright/idempotency-fastify'

const app = Fastify({ logger: true })
await app.register(idempotency, { store: new MemoryStore(), required: ['/payments'] })
```

### NestJS

Import the module, and create the app with `rawBody: true`. Put `@Idempotent()` on a route or a
controller to require a key there.

```ts
import { Module } from '@nestjs/common'
import { NestFactory } from '@nestjs/core'
import { IdempotencyModule, MemoryStore } from '@ember-formwright/idempotency-nest'

@Module({
  imports: [IdempotencyModule.forRoot({ store: new MemoryStore() })],
  controllers: [OrdersController],
})
class AppModule {}

const app = await NestFactory.create(AppModule, { rawBody: true })
```

### Next.js

Make one engine for the app. Then wrap each route handler with it:

```ts
// lib/idempotent.ts
import { MemoryStore, createIdempotency } from '@ember-formwright/idempotency-next'

export const idempotent = createIdempotency({ store: new MemoryStore() })
```

```ts
// app/orders/route.ts
import { idempotent } from '@/lib/idempotent'

export const POST = idempotent(async (request: Request) => {
  const order = await createOrder(await request.json())
  return Response.json(order, { status: 201 })
})
```

A Server Action cannot send a header. Use a route handler for each save.

### Stores in TypeScript

Install `@ember-formwright/idempotency` for its stores, also with the package of another
framework. `RedisStore` takes a node-redis or an ioredis client. `SqlStore` takes a `pg` pool or
a `mysql2` pool. You make the client, so the package has no dependency on it.

The store URLs are secrets. This sample reads them with [Till](https://joegaudet.com/till/):
`till.yml` names the store of each secret, and `@till-ts/node` gives typed access to them. Till
is in preview, so `process.env` also works.

```yaml
# till.yml
version: 1
environments:
  development: { local: true }
  production: { aws: { region: us-east-1 } }
keys:
  REDIS_URL:
    kind: secret
    type: url
    development: literal:redis://localhost:6379
    production: aws-sm://acme/production/app#redis_url
  DATABASE_URL:
    kind: secret
    type: url
    development: literal:postgres://localhost:5432/acme_dev
    production: aws-sm://acme/production/app#database_url
```

```ts
import { createClient } from 'redis'
import pg from 'pg'
import { load } from '@till-ts/node'
import { RedisStore, SqlStore } from '@ember-formwright/idempotency'
import { manifest } from './till.gen.ts' // from `till gen`

const env = await load(manifest)

const redis = await createClient({ url: env.REDIS_URL }).connect()
const redisStore = new RedisStore(redis)

const sqlStore = new SqlStore(new pg.Pool({ connectionString: env.DATABASE_URL }))
await sqlStore.createTable()
```

## Ruby

```ruby
# Gemfile
gem "formwright-idempotency"
gem "redis" # only for RedisStore
```

### Rails

The Railtie adds the middleware when you set a store. Put the settings in
`config/application.rb`:

```ruby
config.idempotency.store = Formwright::Idempotency::MemoryStore.new
config.idempotency.required = ["/payments"]
```

The default scope is the Warden user, as Devise sets it. To require a key on some actions only,
use `idempotent` in a controller. It takes the options of `before_action`:

```ruby
class PaymentsController < ApplicationController
  idempotent only: :create
end
```

### Rack

Add the middleware to `config.ru`. This works for Sinatra, Hanami, Roda and each other Rack app:

```ruby
require "formwright/idempotency"

use Formwright::Idempotency::Middleware,
    store: Formwright::Idempotency::MemoryStore.new,
    scope: ->(request) { request.get_header("HTTP_X_USER") },
    required: ["/payments"]
run MyApp
```

### Stores in Ruby

A server that forks workers, for example Puma in cluster mode, does not share a `MemoryStore`.
Use `RedisStore`, or `ActiveRecordStore` with the table of its generator:

```ruby
redis = Redis.new(url: ENV.fetch("REDIS_URL"))
config.idempotency.store = Formwright::Idempotency::RedisStore.new(redis)
```

```bash
bin/rails generate formwright:idempotency:install
bin/rails db:migrate
```

```ruby
config.idempotency.store = Formwright::Idempotency::ActiveRecordStore.new
```

## Python

Install the extra of your framework and of your store:

```bash
pip install "formwright-idempotency[django]"
pip install "formwright-idempotency[redis]"
pip install "formwright-idempotency[sqlalchemy]"
```

### Django

Add the middleware after `AuthenticationMiddleware`, and set `FORMWRIGHT_IDEMPOTENCY`. The
default scope is the primary key of `request.user`.

```python
MIDDLEWARE = [
    # ...
    "django.contrib.auth.middleware.AuthenticationMiddleware",
    "formwright_idempotency.django.IdempotencyMiddleware",
]

FORMWRIGHT_IDEMPOTENCY = {
    "STORE": "formwright_idempotency.stores.RedisStore",
    "STORE_OPTIONS": {"url": "redis://127.0.0.1:6379/0"},
    "REQUIRED": ["/payments"],
}
```

Django refuses a body over `DATA_UPLOAD_MAX_MEMORY_SIZE` (2.5 MiB by default). So the middleware
protects a body up to that size only. To protect a bigger upload, set that setting higher.

### FastAPI and Starlette

Add the ASGI middleware with an async store:

```python
from fastapi import FastAPI

from formwright_idempotency.asgi import IdempotencyMiddleware
from formwright_idempotency.stores import AsyncMemoryStore

app = FastAPI()
app.add_middleware(IdempotencyMiddleware, store=AsyncMemoryStore(), required=["/payments"])
```

### Flask

Add the extension with a blocking store. A view with `@idempotent` refuses a request with no key.

```python
from flask import Flask

from formwright_idempotency.flask import Idempotency, idempotent
from formwright_idempotency.stores import MemoryStore

app = Flask(__name__)
Idempotency(app, store=MemoryStore())


@app.post("/payments")
@idempotent
def pay(): ...
```

### Stores in Python

Each store is in `formwright_idempotency.stores`. Use `RedisStore` or `SQLAlchemyStore` with
WSGI and Django. Use `AsyncRedisStore` or `AsyncSQLAlchemyStore` with ASGI. `DjangoStore` keeps
the records in the database of the Django ORM.

```python
from sqlalchemy import create_engine

from formwright_idempotency.stores import RedisStore, SQLAlchemyStore

store = RedisStore(url="redis://127.0.0.1:6379/0")
store = SQLAlchemyStore(create_engine("postgresql+psycopg://app@db/app"))
```

## PHP

### Laravel

Install the package, then make the table of the default `database` store:

```bash
composer require formwright/idempotency-laravel
php artisan vendor:publish --tag=idempotency-migrations
php artisan migrate
```

Add the route middleware `idempotent` to each route to protect:

```php
use Illuminate\Support\Facades\Route;

Route::post('/orders', StoreOrder::class)->middleware('idempotent');
Route::post('/payments', StorePayment::class)->middleware('idempotent:required');
```

The default scope is `Auth::id()`. Publish `config/idempotency.php` to change the options:
`php artisan vendor:publish --tag=idempotency-config`.

### Symfony

Install the bundle, add it to `config/bundles.php`, then make the table of the default
`doctrine` store:

```bash
composer require formwright/idempotency-symfony
php bin/console doctrine:migrations:migrate
```

```php
return [
    // ...
    Formwright\Idempotency\Symfony\FormwrightIdempotencyBundle::class => ['all' => true],
];
```

The bundle needs no change to the controllers. Write the options in
`config/packages/formwright_idempotency.yaml`:

```yaml
formwright_idempotency:
  store: doctrine
  required: ['/payments']
```

### Stores in PHP

Each package has three stores: `database` (Laravel) or `doctrine` (Symfony), `redis`, and
`memory` for tests. The database stores work on PostgreSQL, MySQL, MariaDB and SQLite. Delete
the expired rows each hour with `php artisan idempotency:prune` or
`php bin/console idempotency:prune`.

## Java

The Spring Boot starter needs Java 21 or later. It works with Spring Boot 4 and 3, with Spring
MVC.

```kotlin
dependencies {
    implementation("com.joegaudet.formwright:formwright-idempotency-spring-boot-starter:0.1.0")
}
```

The starter configures itself. Set the options in `application.yml`:

```yaml
formwright:
  idempotency:
    store: redis # or memory, or jdbc
    required: /payments
```

The default scope is the user of Spring Security. Put `@Idempotent` on a handler or a
controller to require a key there:

```java
@RestController
class PaymentsController {

  @PostMapping("/payments")
  @Idempotent
  Payment pay(@RequestBody PaymentRequest request) {
    return payments.charge(request);
  }
}
```

The `redis` store uses the `StringRedisTemplate` of the app. The `jdbc` store uses its
`JdbcTemplate`, on PostgreSQL or SQLite.

## C#

```bash
dotnet add package Formwright.Idempotency
```

Add a store and the middleware. Put `UseIdempotency` after `UseAuthentication`. The default scope
is the user of `HttpContext.User`.

```csharp
using Formwright.Idempotency;

var builder = WebApplication.CreateBuilder(args);
builder.Services.AddSingleton<IIdempotencyStore>(new MemoryStore());
builder.Services.AddIdempotency(options => options.Required = new[] { "/payments" });

var app = builder.Build();
app.UseIdempotency();
app.MapPost("/orders", (Order order) => Results.Created($"/orders/{order.Id}", order));
app.Run();
```

To require a key on one endpoint, use `RequireIdempotency()`, or `[Idempotent]` on a handler or a
controller:

```csharp
app.MapPost("/payments", CreatePayment).RequireIdempotency();
```

For more than one process, add `Formwright.Idempotency.Redis` (StackExchange.Redis) or
`Formwright.Idempotency.EntityFrameworkCore` (a SQL database through EF Core).

## Go

```bash
go get github.com/ember-workbench/ember-formwright/go/idempotency
```

Your build gets Gin, Echo or go-redis only when you import the package that uses it.

### net/http

`Middleware` returns a `func(http.Handler) http.Handler`, so chi and other routers can use it
with `r.Use`. Put a middleware that recovers from a panic in front of it.

```go
import "github.com/ember-workbench/ember-formwright/go/idempotency"

options := idempotency.Options{
	Store:    idempotency.NewMemoryStore(),
	Required: idempotency.RequirePaths("/payments"),
}
app := recoverer(idempotency.Middleware(options)(handler))
log.Fatal(http.ListenAndServe(":8080", app))
```

### Gin

```go
import (
	"github.com/gin-gonic/gin"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
	ginidem "github.com/ember-workbench/ember-formwright/go/idempotency/gin"
)

r := gin.New()
r.Use(gin.Recovery(), ginidem.New(ginidem.Options{
	Store:    idempotency.NewMemoryStore(),
	Required: idempotency.RequirePaths("/payments"),
}))
```

### Echo

Import `go/idempotency/echo` for Echo v5, or `go/idempotency/echo4` for Echo v4:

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
	Required: idempotency.RequirePaths("/payments"),
	Logger:   e.Logger,
}))
```

### Stores in Go

`redisstore.New` takes a go-redis v9 client. `sqlstore.New` takes a `*sql.DB` on PostgreSQL
(pgx) or SQLite. `Migrate` makes the table when it is missing.

```go
client := redis.NewClient(&redis.Options{Addr: "127.0.0.1:6379"})
store := redisstore.New(client, redisstore.Options{})

sqlStore := sqlstore.New(db, sqlstore.Options{Dialect: sqlstore.Postgres})
if err := sqlStore.Migrate(ctx); err != nil {
	log.Fatal(err)
}
```

## The options

Each middleware has the same options. Each language writes their names in its own style.

| Option                 | TypeScript         | Ruby, Python, PHP    | Spring Boot          | C# and Go          | Default          |
| ---------------------- | ------------------ | -------------------- | -------------------- | ------------------ | ---------------- |
| The principal          | `scope`            | `scope`              | a scope bean         | `Scope`            | the user         |
| The methods to protect | `methods`          | `methods`            | `methods`            | `Methods`          | POST and PATCH   |
| Refuse a missing key   | `required`         | `required`           | `required`           | `Required`         | no               |
| Keep a response for    | `ttl`              | `ttl`                | `ttl`                | `Ttl`, `TTL`       | 24 hours         |
| Hold a key in flight   | `lockTimeout`      | `lock_timeout`       | `lock-timeout`       | `LockTimeout`      | 60 seconds       |
| The largest body       | `maxBodyBytes`     | `max_body_bytes`     | `max-body-bytes`     | `MaxBodyBytes`     | 10 MiB           |
| The largest response   | `maxResponseBytes` | `max_response_bytes` | `max-response-bytes` | `MaxResponseBytes` | 1 MiB            |
| Save a 5xx response    | `saveServerErrors` | `save_server_errors` | `save-server-errors` | `SaveServerErrors` | no               |
| More headers to save   | `saveHeaders`      | `save_headers`       | `save-headers`       | `SaveHeaders`      | none             |
| Get each event         | `onEvent`          | `on_event`           | an event bean        | `OnEvent`          | lines in the log |

Laravel sets the scope with `Idempotency::scopeUsing()` and the events with
`Idempotency::onEventUsing()`. The default scope is the user of the framework. With no user, it
is a hash of the `Authorization` header. By default, each event writes a line to the log of the
framework. The events `too-large` and `anonymous-scope` write a warning.

The unit of a time is not the same in each language. TypeScript and PHP use milliseconds. Ruby
and Python use seconds. Spring Boot uses a `Duration`, such as `60s`. C# uses a `TimeSpan`, and
Go uses a `time.Duration`. Django writes each option in upper case, for example `MAX_BODY_BYTES`.

## Before production

- **Scope.** A key belongs to one user. The default scope is the signed-in user of the framework.
  With no user, the middleware uses a hash of the `Authorization` header. With no header, all
  clients share one scope, and the middleware writes a warning.
- **Store.** Use a Redis store or a SQL store when the app has more than one process. A SQL store
  keeps each expired row until a job deletes it. Run the delete of your language on a schedule.
- **Order.** Put the middleware after the middleware that finds the user. In Node.js frameworks,
  put it before the body parsers.
- **CORS.** A cross-origin API must allow the request header `Idempotency-Key`. It must also
  expose the response header `Idempotent-Replayed`.
- **Large bodies.** The middleware keeps the body in memory to make its hash. A body over
  `maxBodyBytes` (10 MiB) passes with no protection, and the middleware reports a `too-large`
  event. A form with a 10 MiB file sends a body a little larger than 10 MiB. If a form uploads
  large files, set `maxBodyBytes` higher.
- **Errors.** A 5xx response or an exception does not save a record, so a retry runs the
  handler again.

## Share one Redis between languages

The Redis stores of all the languages write the same records. Each record is one key,
`idempotency:<store key>`, with the same JSON value. So services in different languages can share
one Redis.

## A middleware for another framework

Each package exports its engine, which has no framework code. The READMEs of the TypeScript,
Ruby, Python, PHP and Go packages show how to put the engine in a middleware of your own. Then
run the conformance suite of
[`@ember-formwright/idempotency-conformance`](https://github.com/ember-workbench/ember-formwright/tree/main/packages/idempotency-conformance)
against a conformance app of your middleware.
