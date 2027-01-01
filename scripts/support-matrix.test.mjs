// Checks on protocol/support.json (NFR-5 of the plan) and on the CI jobs that read it: run with
// `node --test scripts/*.test.mjs`.
import assert from 'node:assert/strict'
import { readFileSync, readdirSync } from 'node:fs'
import { describe, it } from 'node:test'
import { lanes, loadSupport, serverArgs } from './support-matrix.mjs'

const root = new URL('../', import.meta.url)
const read = path => readFileSync(new URL(path, root), 'utf8')
const support = loadSupport()
const languages = Object.keys(support.languages)
const apps = readdirSync(new URL('packages/idempotency-conformance/servers.d/', root))
  .filter(file => file.endsWith('.json'))
  .map(file => JSON.parse(read(`packages/idempotency-conformance/servers.d/${file}`)).name)

describe('protocol/support.json', () => {
  it('lists the seven languages', () => {
    assert.deepEqual(languages.sort(), [
      'dotnet',
      'go',
      'java',
      'php',
      'python',
      'ruby',
      'typescript',
    ])
  })

  it('gives each conformance app to one language, so CI starts each app one time', () => {
    const listed = languages.flatMap(language => support.languages[language].servers)
    assert.deepEqual([...listed].sort(), [...apps].sort())
  })

  for (const language of languages) {
    const { toolchain, lanes: byName } = support.languages[language]

    it(`${language}: has a newest and a previous lane with the same keys`, () => {
      assert.deepEqual(Object.keys(byName), ['newest', 'previous'])
      assert.deepEqual(Object.keys(byName.newest), Object.keys(byName.previous))
      assert.ok(toolchain in byName.newest, `the lanes give the version of ${toolchain}`)
    })

    it(`${language}: each version is a string, so YAML and the shell read it as it is`, () => {
      for (const lane of Object.values(byName)) {
        for (const version of Object.values(lane)) assert.equal(typeof version, 'string')
      }
    })
  }
})

describe('support-matrix.mjs', () => {
  const fixture = {
    languages: {
      go: {
        toolchain: 'go',
        servers: ['nethttp', 'gin'],
        lanes: { newest: { go: '1.27', echo: '5' }, previous: { go: '1.26', echo: '4' } },
      },
    },
  }

  it('turns the lanes of a language into a GitHub Actions matrix', () => {
    assert.deepEqual(lanes(fixture, 'go'), {
      include: [
        { lane: 'newest', go: '1.27', echo: '5' },
        { lane: 'previous', go: '1.26', echo: '4' },
      ],
    })
  })

  it('gives the --server arguments of a language', () => {
    assert.equal(serverArgs(fixture, 'go'), '--server nethttp --server gin')
  })

  it('refuses a language that the file does not list', () => {
    assert.throws(() => lanes(fixture, 'cobol'), /cobol is not in protocol\/support.json/)
  })
})

describe('the CI jobs', () => {
  for (const language of languages) {
    it(`${language}: a workflow runs each lane, with the unit tests and the conformance apps`, () => {
      const workflow = read(`.github/workflows/idempotency-${language}.yml`)
      assert.match(workflow, new RegExp(`support-matrix\\.mjs lanes ${language}\\b`))
      assert.match(workflow, /fromJSON\(needs\.lanes\.outputs\.matrix\)/)
      assert.match(workflow, new RegExp(`support-matrix\\.mjs servers ${language}\\b`))
    })

    // NFR-1 of the plan: a weekly run on CI hardware measures the added time of each app.
    it(`${language}: a weekly run measures NFR-1 with --bench`, () => {
      const workflow = read(`.github/workflows/idempotency-${language}.yml`)
      assert.match(workflow, /^ {2}schedule:\n {4}- cron: '\d+ \d+ \* \* \d'$/m)
      assert.match(workflow, /^ {2}workflow_dispatch:$/m)
      // The values go through env, so the shell never reads them as code.
      assert.match(workflow, /^ +SERVERS: \$\{\{ needs\.lanes\.outputs\.servers \}\}$/m)
      assert.match(
        workflow,
        /^ +CONFORMANCE_FLAGS: \$\{\{ \(github\.event_name == 'schedule' \|\| github\.event_name == 'workflow_dispatch'\) && '--bench' \|\| '' \}\}$/m,
      )
      assert.match(workflow, /run: pnpm conformance \$\{SERVERS\} \$\{CONFORMANCE_FLAGS\}$/m)
      // A weekly run must not stop a run of a push to main, and the reverse.
      assert.match(
        workflow,
        new RegExp(
          `group: idempotency-${language}-\\$\\{\\{ github\\.ref \\}\\}-\\$\\{\\{ github\\.event_name \\}\\}`,
        ),
      )
    })
  }

  it('the static job starts no conformance app: each language job starts its own', () => {
    assert.doesNotMatch(read('.github/workflows/ci.yml'), /pnpm conformance/)
  })
})
