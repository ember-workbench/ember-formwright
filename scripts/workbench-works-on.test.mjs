// The site shows the shared Ember Workbench "Works on" rack at the top of #idempotency: a gem for
// each host of the idempotency middlewares and their stores. Its source is workbench-works-on.json.
// Run with `node --test scripts/*.test.mjs`. `node scripts/workbench-works-on/works-on.mjs` writes
// the rack, and `--registries` updates the versions.
import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'
import { describe, it } from 'node:test'
import { fileURLToPath } from 'node:url'

const ROOT = fileURLToPath(new URL('..', import.meta.url))
const SETTINGS = new URL('../workbench-works-on.json', import.meta.url)

describe('Ember Workbench Works on rack', () => {
  it('is current, and each entry names a package folder of the repo', async () => {
    assert.ok(existsSync(SETTINGS), 'workbench-works-on.json is missing')
    const { check } = await import('./workbench-works-on/works-on.mjs')
    assert.deepEqual(check(ROOT), [])
  })

  // One package can plug into more than one host: the Python package serves Django, FastAPI and
  // Flask. These packages have no host of their own, so the rack does not show them:
  // packages/idempotency-conformance (the test suite), php/formwright-idempotency (the PSR-15
  // engine under Laravel and Symfony), java/formwright-idempotency-core (the engine under the
  // Spring Boot starter) and dotnet/src/Formwright.Idempotency.Redis (the Redis gem shows the
  // TypeScript store).
  it('has each idempotency middleware and each store package of the repo', () => {
    const config = JSON.parse(readFileSync(SETTINGS, 'utf8'))
    const paths = config.shelves.flatMap(shelf => shelf.entries.map(entry => entry.path))
    assert.deepEqual([...new Set(paths)].sort(), [
      'dotnet/src/Formwright.Idempotency',
      'dotnet/src/Formwright.Idempotency.EntityFrameworkCore',
      'go/idempotency',
      'java/formwright-idempotency-spring-boot-starter',
      'packages/idempotency',
      'packages/idempotency-express',
      'packages/idempotency-fastify',
      'packages/idempotency-koa',
      'packages/idempotency-nest',
      'packages/idempotency-next',
      'php/formwright-idempotency-laravel',
      'php/formwright-idempotency-symfony',
      'python/formwright-idempotency',
      'ruby/formwright-idempotency',
    ])
  })
})
