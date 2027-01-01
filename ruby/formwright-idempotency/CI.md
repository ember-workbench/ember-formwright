# CI of formwright-idempotency

`.github/workflows/idempotency-ruby.yml` runs the gem on each lane of `protocol/support.json`
(NFR-5 of the plan). This file tells how a lane gets its gems and what the job runs. It also
tells how to run a lane on your computer, and how to change a lane.

## 1. The lanes

| Lane       | Ruby | Rails | Rack | Gemfile                     |
| ---------- | ---- | ----- | ---- | --------------------------- |
| `newest`   | 4.0  | 8.1   | 3.2  | `gemfiles/newest.gemfile`   |
| `previous` | 3.4  | 7.2   | 2.2  | `gemfiles/previous.gemfile` |

`protocol/support.json` gives the versions. Each lane Gemfile has a committed lockfile next to
it, for example `gemfiles/newest.gemfile.lock`. `gemfiles/common.rb` lists the gems of the specs
and of the conformance apps. The lane Gemfiles and the `Gemfile` load it with `eval_gemfile`.

The `Gemfile` and `Gemfile.lock` of this folder are for work on your computer. CI does not use
them.

## 2. How a lane gets its gems

The job sets `BUNDLE_GEMFILE` to the Gemfile of its lane, at the job level:

- `ruby/setup-ruby` installs the Bundler of the lane lockfile, then the gems of the lane, in
  deployment mode. A lockfile that does not agree with its Gemfile stops the job.
- Each `bundle exec` of the job uses the gems of the lane.
- `pnpm conformance` gives its environment to each app that it starts. The entries in
  `packages/idempotency-conformance/servers.d/` start the apps with `bundle exec puma`. Thus each
  app also runs on the gems of the lane.

`gemfiles/check_lane.rb` compares the Ruby, Rails and Rack of the lane with
`protocol/support.json`. The job runs it before the specs. Thus a lockfile that does not agree
with `protocol/support.json` stops the job.

Each lane has its own Gemfile and lockfile, as with the Appraisal gem, but with no Appraisal gem:

- The lockfile fixes each gem. A run of a lane gives the same result on each computer.
- `ruby/setup-ruby` supports `BUNDLE_GEMFILE`, and it caches the gems of each lockfile.
- The apps get the lane from the environment, so the `servers.d` entries name no lane.

## 3. What the job runs

For each lane, with Redis and PostgreSQL as services:

1. `ruby/setup-ruby` with the Ruby of the lane and `bundler-cache: true`.
2. `bundle exec ruby gemfiles/check_lane.rb <lane>`.
3. `bundle exec rspec`. The specs of `RedisStore` and of PostgreSQL run, because the job sets
   `FW_IDEM_REDIS_URL` and `FW_IDEM_POSTGRES_URL`.
4. Node 24 and pnpm, the build of the runner, then
   `pnpm conformance $(node scripts/support-matrix.mjs servers ruby)`. This starts the apps
   `rails`, `rack`, `rails-redis` and `rails-sql`. Each app must pass 38 of 38 cases.

One more job, `rubocop`, runs the linter one time. `.rubocop.yml` has its rules. The linter has a
Gemfile of its own, `gemfiles/rubocop.gemfile`, so it does not change the gems of a lane. To run it
in `ruby/formwright-idempotency`:

```bash
export BUNDLE_GEMFILE="$PWD/gemfiles/rubocop.gemfile"
bundle install
bundle exec rubocop
unset BUNDLE_GEMFILE
```

## 4. Run a lane on your computer

Start Redis and PostgreSQL in Docker:

```bash
docker run -d --name fw-idem-redis -p 6379:6379 redis:7
docker run -d --name fw-idem-postgres -p 5432:5432 \
  -e POSTGRES_PASSWORD=postgres -e POSTGRES_DB=fw_idem_ruby postgres:16
until docker exec fw-idem-postgres pg_isready -U postgres; do sleep 1; done
export FW_IDEM_REDIS_URL=redis://127.0.0.1:6379
export FW_IDEM_POSTGRES_URL=postgres://postgres:postgres@127.0.0.1:5432/fw_idem_ruby
```

Install the packages and build the runner at the root of the repository, with Node 24 and pnpm:

```bash
pnpm install --frozen-lockfile
pnpm --filter @ember-formwright/idempotency --filter @ember-formwright/idempotency-conformance build
```

### 4.1 In Docker

Your computer does not need the Ruby of the lane. Run this command at the root of the
repository. Set `LANE` and `RUBY` from the table in section 1:

```bash
LANE=previous RUBY=3.4
docker run --rm --network host -v "$PWD:$PWD" -w "$PWD" -e "LANE=$LANE" \
  -e "BUNDLE_GEMFILE=$PWD/ruby/formwright-idempotency/gemfiles/$LANE.gemfile" \
  -e FW_IDEM_REDIS_URL -e FW_IDEM_POSTGRES_URL "ruby:$RUBY" bash -c '
    set -e
    curl -fsSL https://nodejs.org/dist/v24.11.1/node-v24.11.1-linux-x64.tar.xz | tar -xJ -C /opt
    export PATH="/opt/node-v24.11.1-linux-x64/bin:$PATH"
    gem install bundler -v 4.0.18
    cd ruby/formwright-idempotency
    bundle install
    bundle exec ruby gemfiles/check_lane.rb "$LANE"
    bundle exec rspec
    cd ../..
    node packages/idempotency-conformance/src/cli.ts $(node scripts/support-matrix.mjs servers ruby)
  '
```

The command gets Node for Linux x64. On an ARM computer, write `linux-arm64` in the two Node
paths. `--network host` lets the container reach Redis and PostgreSQL. On Linux, Docker runs as
root. If the container writes a file into the repository, change its owner with `chown`.

### 4.2 With the Ruby of the lane

Install the Ruby of the lane, for example with ruby-build. On Ubuntu 24.04:

```bash
sudo apt-get update
sudo apt-get install -y build-essential git curl libssl-dev libyaml-dev libffi-dev zlib1g-dev libreadline-dev
git clone https://github.com/rbenv/ruby-build.git "$HOME/ruby-build"
sudo PREFIX=/usr/local "$HOME/ruby-build/install.sh"
ruby-build 3.4.13 "$HOME/.rubies/ruby-3.4.13"
export PATH="$HOME/.rubies/ruby-3.4.13/bin:$PATH"
gem install bundler -v 4.0.18
```

Then set `BUNDLE_GEMFILE` to an absolute path, and run the steps of the job:

```bash
export BUNDLE_GEMFILE="$PWD/ruby/formwright-idempotency/gemfiles/previous.gemfile"
cd ruby/formwright-idempotency
bundle install
bundle exec ruby gemfiles/check_lane.rb previous
bundle exec rspec
cd ../..
pnpm conformance $(node scripts/support-matrix.mjs servers ruby)
```

With no `BUNDLE_GEMFILE`, Bundler uses the `Gemfile` of this folder. With no
`FW_IDEM_REDIS_URL` and no `FW_IDEM_POSTGRES_URL`, the specs of `RedisStore` and of PostgreSQL
do not run. The runner then skips `rails-redis` and `rails-sql` too.

## 5. Change a lane

When `protocol/support.json` gives new Ruby versions, do these steps:

1. Change the Rails and the Rack of each changed lane in `gemfiles/<lane>.gemfile`. When a
   framework gets a new major, the old `newest` versions go to `previous`.
2. Update the lockfile of the lane with the Ruby of the lane. The lockfile keeps its platforms.
   In Docker, at the root of the repository:

   ```bash
   LANE=newest RUBY=4.0
   docker run --rm -v "$PWD:$PWD" -w "$PWD/ruby/formwright-idempotency" \
     -e "BUNDLE_GEMFILE=$PWD/ruby/formwright-idempotency/gemfiles/$LANE.gemfile" "ruby:$RUBY" \
     sh -c 'gem install bundler -v 4.0.18 && bundle lock --update'
   ```

3. Run the lane (section 4). `check_lane.rb` must agree with `protocol/support.json`.
4. Commit the Gemfile and its lockfile.

To update the gems of a lane with no new version in `protocol/support.json`, do step 2 only.

## 6. NFR-1: the time that the middleware adds

Add `--bench` to `pnpm conformance`. The limit is 2 ms for the memory store and 5 ms for Redis
and SQL:

```bash
pnpm conformance --bench --server rails
pnpm conformance --bench --server rack
pnpm conformance --bench --bench-limit 5 --server rails-redis
pnpm conformance --bench --bench-limit 5 --server rails-sql
```

## 7. FW-2: a 10 MiB upload

`bench/fw2.rb` sends a 10 MiB multipart/form-data POST to the Rails and the Rack apps, with a key
and with no key. Run it in `ruby/formwright-idempotency`:

```bash
bundle exec ruby bench/fw2.rb 20
bundle exec ruby bench/fw2.rb --in-process 20
```

The first form uses Puma and reads the peak memory of each server. The second form calls the
apps in one process and counts the bytes that Ruby allocates. A shared computer changes the
times of the first form much, so use the second form to compare.
