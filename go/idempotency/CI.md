# CI for the Go module

These commands run the checks of `go/idempotency` on Ubuntu 24.04 (GitHub Actions
`ubuntu-latest`). The workflow `.github/workflows/idempotency-go.yml` runs them. Run them from the
root of the repository.

## The lanes

The module supports the two newest Go versions. `protocol/support.json` gives them as two lanes,
and the workflow reads that file. Run each step below one time on each lane.

| Lane       | Go   | `GOTOOLCHAIN` on your computer |
| ---------- | ---- | ------------------------------ |
| `newest`   | 1.27 | `go1.27.4`                     |
| `previous` | 1.26 | `go1.26.11`                    |

The `go` line of `go.mod` is `go 1.26.0`, so each Go 1.26 release builds the module. Do not raise
it while CI tests Go 1.26. Each lane uses the versions of Gin, Echo and go-redis in `go.mod`. Gin
has one major (v1). Each lane builds and tests the Echo v5 middleware (`echo`) and the Echo v4
middleware (`echo4`).

## 1. Install the toolchain

In GitHub Actions, `actions/setup-go` installs the Go of the lane (`go-version: 1.27.x` or
`1.26.x`). The workflow sets `GOTOOLCHAIN=local`, so that the `toolchain` line of `go.mod` does
not select another Go.

On your computer, install a Go from Ubuntu and `gcc`. The race detector needs `gcc`. Then set
`GOTOOLCHAIN` to the toolchain of the lane. Go downloads that toolchain from the Go module proxy
(`proxy.golang.org`) one time.

```bash
sudo apt-get update
sudo apt-get install -y golang-go gcc
export GOTOOLCHAIN=go1.27.4   # the previous lane: GOTOOLCHAIN=go1.26.11
go version                    # go version go1.27.4 linux/amd64
```

`GOTOOLCHAIN` changes the `go` command only. The `gofmt` on the `PATH` stays the Go of Ubuntu.
Use `"$(go env GOROOT)/bin/gofmt"` to get the `gofmt` of the lane.

## 2. Install the dependencies

```bash
cd go/idempotency
go mod download
go mod verify
```

## 3. Start the services

The Redis and Postgres tests need Redis 7 and Postgres 16. Start them with Docker:

```bash
docker run -d --name fw-redis -p 6379:6379 redis:7
docker run -d --name fw-postgres -p 5432:5432 -e POSTGRES_PASSWORD=postgres postgres:16
until docker exec fw-postgres pg_isready -U postgres; do sleep 1; done
until docker exec fw-redis redis-cli ping; do sleep 1; done
docker exec fw-postgres psql -U postgres -c 'CREATE DATABASE fw_idem_go'
export FW_IDEM_REDIS_URL=redis://127.0.0.1:6379
export FW_IDEM_POSTGRES_URL=postgres://postgres:postgres@127.0.0.1:5432/fw_idem_go
```

The workflow uses `services:` instead. `POSTGRES_DB: fw_idem_go` makes the database:

```yaml
services:
  redis:
    image: redis:7
    ports: ['6379:6379']
    options: --health-cmd "redis-cli ping" --health-interval 5s --health-retries 10
  postgres:
    image: postgres:16
    env:
      POSTGRES_PASSWORD: postgres
      POSTGRES_DB: fw_idem_go
    ports: ['5432:5432']
    options: --health-cmd pg_isready --health-interval 5s --health-retries 10
```

The SQL store creates its table. You do not need a migration.

## 4. Run the checks and the unit tests

```bash
cd go/idempotency
test -z "$("$(go env GOROOT)/bin/gofmt" -l .)"
go vet ./...
go mod tidy -diff
go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.14.0
"$(go env GOPATH)/bin/golangci-lint" run ./...
go test -race -count=1 -v ./... | tee /tmp/go-test.log
! grep -e '--- SKIP' /tmp/go-test.log
```

The workflow runs `golangci-lint` on the newest lane only. `.golangci.yml` has its rules.

With no `FW_IDEM_REDIS_URL`, the test `TestRedisStoreOnRedis` skips. With no
`FW_IDEM_POSTGRES_URL`, the tests `TestPostgresStore` and `TestPostgresStoreOnTheRealClock`
skip. The workflow sets both variables. It also looks for `--- SKIP` in the output of
`go test -v`, so a skip fails the job. Do not use `-json` for this check: `go test -json` also
writes `"Action":"skip"` for a package with no test files.

The Redis tests use a random key prefix for each test. They do not run `FLUSHDB`.

## 5. Run the conformance suite

The conformance runner needs Node 24 and pnpm. From `go/idempotency`, it builds each app with
`go build -o dist/conformance/<app>`, then starts the binary with `exec`. So each app uses the Go
of the lane, and the runner stops the app itself. Build the module first, so that the first
start does not compile.

```bash
pnpm install --frozen-lockfile
pnpm --filter @ember-formwright/idempotency --filter @ember-formwright/idempotency-conformance build
(cd go/idempotency && go build ./...)
pnpm conformance $(node scripts/support-matrix.mjs servers go)
```

The `servers` of the `go` block of `protocol/support.json` give the apps:

| App             | Port | Framework | Store        |
| --------------- | ---- | --------- | ------------ |
| `nethttp`       | 4361 | net/http  | memory       |
| `gin`           | 4362 | Gin       | memory       |
| `echo`          | 4363 | Echo v5   | memory       |
| `echo4`         | 4364 | Echo v4   | memory       |
| `nethttp-redis` | 4461 | net/http  | `redisstore` |
| `nethttp-sql`   | 4561 | net/http  | `sqlstore`   |

Each app must pass 38 of 38 cases. The runner skips `nethttp-redis` and `nethttp-sql` when their
variable is not set. Add `--bench` to print the time that the middleware adds.

The start commands do not use `go run`. The runner stops an app with `SIGTERM`, and then
`go run` does not delete its build folder in `/tmp`. The binaries in `dist/conformance/` stay,
and git ignores them.

## 6. The FW-2 measurement (not a gate)

`internal/fw2` sends 10 MiB multipart POSTs through each middleware, with a key and with no
key. Run each case in its own process:

```bash
cd go/idempotency
for framework in nethttp gin echo; do
  for key in false true; do
    go run ./internal/fw2 -framework "$framework" -key="$key" -n 50
  done
done
```
