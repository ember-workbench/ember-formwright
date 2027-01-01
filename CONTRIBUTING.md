# Contributing

## Setup

```bash
pnpm install
pnpm build   # the test app and examples import the packages' built output
pnpm start   # the demo (test-app); Vite prints its URL
```

pnpm runs scripts on Node 24 (`useNodeVersion` in `pnpm-workspace.yaml`); ember-eslint-parser
fails on some Node 22 releases.

## Skillsaw setup

Use Node.js 24.11.1 and the pnpm version in [package.json](package.json).
Run these steps from the repository root in a fresh checkout.
Git tracks the [Skillsaw configuration](.skillsaw/config.json).
Git ignores the local copies of the skills, rules and procedures.

1. Install the development dependencies.

   ```sh
   pnpm install --frozen-lockfile
   ```

2. Copy the Skillsaw skills, rules and procedures into the checkout.

   ```sh
   pnpm exec skillsaw install
   ```

3. Make sure that Skillsaw shows `Formwright` as the project name.

   ```sh
   pnpm exec skillsaw livery show
   ```

## The gate

CI runs exactly these; run them before opening a PR.

```bash
pnpm format:check
pnpm build
pnpm lint
pnpm typecheck
node --test scripts/*.test.mjs
pnpm test:packages                      # the plain TypeScript packages (node:test)
pnpm conformance $(node scripts/support-matrix.mjs servers typescript)  # the Node middlewares, over HTTP
pnpm test                               # test-app, Ember 7.3
pnpm --filter docs-app test             # every guide example and page
pnpm --filter ember-classic test        # the classic ember-cli example
```

### The Node.js middlewares on each lane

`.github/workflows/idempotency-typescript.yml` runs the build, the tests and the conformance apps
of the `packages/idempotency*` packages on each lane of `protocol/support.json`:

| Lane     | Node.js | Hono | Express | Koa | Fastify | NestJS | Next.js (API only) |
| -------- | ------- | ---- | ------- | --- | ------- | ------ | ------------------ |
| newest   | 26      | 4    | 5       | 3   | 5       | 12     | 16                 |
| previous | 24      | 3    | 4       | 2   | 4       | 11     | 15                 |

The lockfile has the newest majors. The previous lane installs the older majors in the step
"Install the frameworks of the lane". No package installs Next.js: the Next.js package uses
only the Fetch API. The last step, `pnpm exec node scripts/typescript-lane.mjs <lane>`, stops
the job when Node.js or a framework is not the version of the lane.

`pnpm-workspace.yaml` runs each pnpm script on Node.js 24.11.1 (`useNodeVersion`). The workflow
removes that line, so pnpm uses the Node.js of the lane. To run the previous lane on your
computer:

1. Remove the `useNodeVersion` line from `pnpm-workspace.yaml`. Put Node.js 24 first on your
   `PATH`.
2. Run `pnpm install`. Then run the commands of the step "Install the frameworks of the lane",
   with the majors of the lane.
3. Run `pnpm --filter "./packages/idempotency*" build` and
   `pnpm --filter "./packages/idempotency*" test`. Then run the conformance apps and
   `pnpm exec node scripts/typescript-lane.mjs previous`.
4. Revert `pnpm-workspace.yaml`, `pnpm-lock.yaml` and each `package.json`. Then run
   `pnpm install --force`. A plain `pnpm install` does not put back each link of
   `node_modules/.pnpm/node_modules`, and `pnpm typecheck` then fails.

### The idempotency middlewares of other languages

Each language has its own toolchain and its own CI workflow,
`.github/workflows/idempotency-<language>.yml`. A workflow runs the unit tests and the
conformance apps of its language on each lane of `protocol/support.json`: the newest and the
previous major of each framework and language. When you change a package of a language, run its
gate. The `CI.md` of the package gives the setup, the services and each command.

| Language | Package                                                 | Gate                                                                                                |
| -------- | ------------------------------------------------------- | --------------------------------------------------------------------------------------------------- |
| Ruby     | `ruby/formwright-idempotency`                           | `bundle exec rspec`, and `bundle exec rubocop` with the Gemfile of the linter (`CI.md`)             |
| Python   | `python/formwright-idempotency`                         | `uv run ruff check`, `uv run ruff format --check`, `uv run mypy`, `uv run pytest`                   |
| PHP      | `php/formwright-idempotency`, `-laravel` and `-symfony` | `composer install`, then `vendor/bin/pest`, in each package                                         |
| Java     | `java`                                                  | `./gradlew build`                                                                                   |
| C#       | `dotnet`                                                | `dotnet build dotnet/Formwright.Idempotency.sln`, then `dotnet test` on the solution                |
| Go       | `go/idempotency`                                        | `gofmt -l .`, `go vet ./...`, `go mod tidy -diff`, `golangci-lint run ./...`, `go test -race ./...` |

Then run the conformance apps of the language from the root:
`pnpm conformance $(node scripts/support-matrix.mjs servers <language>)`. An app that needs
Redis, PostgreSQL or MySQL runs only when `FW_IDEM_REDIS_URL`, `FW_IDEM_POSTGRES_URL` or
`FW_IDEM_MYSQL_URL` is set. To add a framework version, change `protocol/support.json`: the
workflow reads its lanes.

CI also runs the suite against the previous LTS (6.12) by overriding `ember-source` for the
whole workspace. To do that locally, add `ember-source: ~6.12.0` under `overrides:` in
`pnpm-workspace.yaml`, then run `pnpm install --no-frozen-lockfile && pnpm build && pnpm test`
(and revert both files afterwards). Overriding only the test app loads two copies of Ember.

## Tests first

Behaviour changes start with a failing test in `test-app/tests/`. Prefer the harness
(a `FormHarness` subclass with `@field` declarations; see `test-app/tests/helpers/test-form.ts`)
over raw selectors. A new control gets a `FieldHarness` subclass.

## Changesets

Every change to a published package needs a changeset (`pnpm changeset`). The packages version
together.

## Releasing

A release is cut by pushing a tag. Nothing publishes on merge.

1. PRs that change a published package carry a changeset (`pnpm changeset`). While any are
   pending on `main`, CI keeps a "chore: version packages" PR open with the next version and
   the changelogs.
2. Merge that PR.
3. Tag the merge commit with the new version and push the tag:

   ```bash
   git switch main && git pull
   git tag -a v1.2.3 -m v1.2.3
   git push origin v1.2.3
   ```

`release.yml` checks that the tag is on `main` and matches every public package's version,
publishes whatever is not already on npm through `scripts/release-kit/publish.mjs` (OIDC trusted
publishing with provenance; an optional `NPM_TOKEN` secret publishes a package that has no trust setting yet), then creates the GitHub release. If a run
fails, re-run it: it skips what is already published.

`release.yml` and `scripts/release-kit/` come from the Ember Workbench release kit. Do not edit
them. Change `release-kit.json`, then run `node scripts/release-kit/release-kit.mjs`. The test
`scripts/release-kit.test.mjs` fails when they are not current. `scripts/release-kit/README.md`
has the details.

**A new package** cannot publish through OIDC until its name is on npm: npm sets a trusted
publisher only for a name that exists. Before the version PR that adds the package merges, claim
the name from your laptop with `node scripts/release-kit/claim.mjs <name> --yes`. It publishes a
deprecated 0.0.0 stub with 2FA, and sets `ember-workbench/ember-formwright` / `release.yml` as the
trusted publisher. The tag release then publishes the first real version through OIDC.

The version PR is opened by a GitHub App, not `GITHUB_TOKEN`: GitHub runs no workflows for
pushes made with `GITHUB_TOKEN`, so the PR would never get its required checks. One App serves
every repository that uses this workflow. Until the App is set up, the version job is skipped,
and the release script opens the version PR as the person releasing. To set the App up:

1. Create a GitHub App (Settings → Developer settings → GitHub Apps → New) with webhooks off and
   repository permissions **Contents: read and write** and **Pull requests: read and write**.
2. Install it on this repository.
3. Generate a private key, then in this repository (Settings → Secrets and variables → Actions)
   add the variable `RELEASE_APP_CLIENT_ID` (the App's client ID) and the secret
   `RELEASE_APP_PRIVATE_KEY` (the whole `.pem` file).

### The server packages of other languages

**Ruby and Python** publish through `release.yml`, on the `v*` tag of the npm packages.
`release-kit.json` lists them. On each `v*` tag, `release.yml` builds the gem and the PyPI package.
It publishes only a version that the registry does not have. So change the version in the files
of the package before the tag:

- Ruby: `ruby/formwright-idempotency/lib/formwright/idempotency/version.rb`
- Python: `python/formwright-idempotency/pyproject.toml`

The trusted publisher on RubyGems.org and on PyPI names `ember-workbench/ember-formwright`,
`release.yml` and the environment `release`. `scripts/release-kit/README.md` gives the forms.

**PHP, Java, C# and Go** release on a tag of their own, through `release-servers.yml`. The kit does
not cover their registries. Change the version in the files of the package first. PHP and Go have
no version file: the tag is the version.

| Language | Tag                     | Version file                   | Registry      |
| -------- | ----------------------- | ------------------------------ | ------------- |
| PHP      | `php/v0.1.0`            | none                           | Packagist     |
| Java     | `java/v0.1.0`           | `java/build.gradle.kts`        | Maven Central |
| C#       | `dotnet/v0.1.0`         | `dotnet/Directory.Build.props` | NuGet         |
| Go       | `go/idempotency/v0.1.0` | none                           | Go proxy      |

```bash
git switch main && git pull
git tag -a java/v0.1.0 -m java/v0.1.0
git push origin java/v0.1.0
```

The workflow checks that the tag is on `main` and matches the version file. Then it publishes the
package of that language. The header of `release-servers.yml` gives the setting of each registry:
the trusted publisher, the secrets and the variables. Packagist reads a package from the root of
a repository, so the workflow pushes each PHP package to its own repository first.

## The guide

`docs-app/` is the guide at `/formwright/guide/`, built with [Kolay](https://github.com/universal-ember/kolay).
`pnpm guide:start` serves it locally.

- Pages are markdown in `docs-app/app/templates/<section>/<page>.md`; `meta.json` files set the
  order. Add a new page to `PAGES` in `docs-app/tests/acceptance/pages-test.ts`.
- Examples are `.gts` files in `docs-app/app/examples/`. Each exports a default component taking
  `@model`, and a `createModel()` function. Show one in a page with `<Example @name="…" />`.
- Every example has a test, `docs-app/tests/examples/<name>-test.gts`, written with harness
  classes and ending in an axe audit. The guide shows it in the example's Test tab, so write it
  as you'd want a reader to write theirs.
- Callouts are `<div class="callout">` blocks with a blank line inside, so markdown still works.

## Stories

Each component and control has a story in `test-app/app/stories/`, shown with
[Jig](https://ember-workbench.dev/jig/). `pnpm start` serves them at http://localhost:4200/jig/, and
`pnpm stories:build` builds them into `docs/site/stories/`, which Pages publishes. Each story is
also a test in `pnpm test` (`test-app/tests/stories-test.ts`): it must render with no error.
The stories page loads `test-app/jig/joinery-*.css`, so the stories have Joinery's look; the app
and its tests keep Formwright's own theme.

## The website

`docs/site/` is hand-written HTML, not generated; the live demo is `test-app/app`, built into
`docs/site/demo/` by `pnpm demo:build`. When a change touches anything the site shows
(packages, controls, arguments, an API used in a snippet), update `docs/site/` in the same PR.
When the headline changes, render the share image again:
`node scripts/workbench-footer/card.mjs docs/site/index.html docs/site/social-card.png`.

The plan is a skillsaw page in `docs/prd/`, with the knowledge base `docs/index.html` (see
"Plans and decisions" in AGENTS.md). `pages.yml` copies them into `docs/` of the site, so the
knowledge base is at https://ember-workbench.dev/formwright/docs/index.html.

The **API reference** at `/formwright/api/` is generated: TypeDoc builds it from the
packages' TSDoc (`pnpm docs:api`, after `pnpm build`) into `docs/api/`, styled by `docs/api.css`
and `scripts/typedoc-site.mjs`, with `docs/api/llms-full.txt` beside it. TypeDoc can't read
`.gts`, so the Ember packages are documented from their emitted declarations (each one's
`typedoc.jsonc` and `tsconfig.typedoc.json`). A component's page shows its signature, not its
class members. Pages deploys the reference from the latest release tag's sources, after each
release. `node --test scripts/*.test.mjs` fails on any warning: an exported declaration without
a doc comment, a broken `{@link}`, or an exported signature that names a type the package
doesn't export (list a type meant to stay private in the package's `typedoc.jsonc`
`intentionallyNotExported`). `@ember-formwright/ember` and `@ember-formwright/test-support`
don't check for missing doc comments or unexported types yet: their `typedoc.jsonc` turns that
off until their comments are filled in.

To preview the site with the reference, assembled the way Pages deploys it:

```bash
pnpm build && pnpm docs:api && rm -rf _site && cp -R docs/site _site && cp -R docs/api _site/api
npx @skillsaw/cli@0.6 publish tree --assets files --out _site/docs
python3 -m http.server 8766 --directory _site
```
