// Checks on scripts/typescript-lane.mjs and on the lanes of the TypeScript CI job (NFR-5 of the
// plan): run with `node --test scripts/*.test.mjs`.
import assert from 'node:assert/strict'
import { existsSync, readFileSync, readdirSync } from 'node:fs'
import { describe, it } from 'node:test'
import { loadSupport } from './support-matrix.mjs'
import { FRAMEWORKS, inLane, installed, mismatches } from './typescript-lane.mjs'

const root = new URL('../', import.meta.url)
const read = path => readFileSync(new URL(path, root), 'utf8')
const manifest = dir => JSON.parse(read(`${dir}/package.json`))
const { lanes } = loadSupport().languages.typescript
const workflow = read('.github/workflows/idempotency-typescript.yml')
const steps = workflow.slice(workflow.indexOf('    steps:\n')).split('\n      - ').slice(1)

describe('typescript-lane.mjs', () => {
  it('has an entry for each framework of the TypeScript lanes', () => {
    const keys = Object.keys(lanes.newest).filter(key => key !== 'node')
    assert.deepEqual(Object.keys(FRAMEWORKS).sort(), keys.sort())
  })

  it('finds each framework as a dev dependency of the package that tests it', () => {
    for (const packages of Object.values(FRAMEWORKS)) {
      for (const { dir, name } of packages) {
        assert.ok(name in (manifest(dir).devDependencies ?? {}), `${dir} installs ${name}`)
      }
    }
  })

  it('finds no package that installs next, so the next value of a lane is the API version only', () => {
    const dirs = readdirSync(new URL('packages/', root)).filter(dir =>
      existsSync(new URL(`packages/${dir}/package.json`, root)),
    )
    for (const dir of dirs) {
      const { dependencies, devDependencies, peerDependencies } = manifest(`packages/${dir}`)
      for (const list of [dependencies, devDependencies, peerDependencies]) {
        assert.ok(!('next' in (list ?? {})), `packages/${dir} installs next: add it to FRAMEWORKS`)
      }
    }
  })

  it('reads a lane value as a major or a minor', () => {
    assert.ok(inLane('26.14.0', '26'))
    assert.ok(inLane('8.1.2', '8.1'))
    assert.ok(inLane('11', '11'))
    assert.ok(!inLane('42.0.0', '4'))
    assert.ok(!inLane('5.3.0', '4'))
  })

  it('reports each version that is not in the lane', () => {
    const found = [
      { key: 'node', name: 'node', version: '24.11.1' },
      { key: 'express', name: 'express', version: '5.3.0' },
      { key: 'nest', name: '@nestjs/core', version: '11.2.12' },
    ]
    assert.deepEqual(mismatches('previous', { node: '24', express: '4', nest: '11' }, found), [
      'previous: express is 5.3.0, but protocol/support.json gives express 4',
    ])
  })

  it('reads the Node.js that runs it, then each framework from node_modules', () => {
    const found = installed(root)
    assert.deepEqual(found[0], { key: 'node', name: 'node', version: process.versions.node })
    assert.deepEqual(
      found.slice(1).map(({ name }) => name),
      Object.values(FRAMEWORKS).flatMap(packages => packages.map(({ name }) => name)),
    )
    for (const { version } of found) assert.match(version, /^\d+\.\d+\.\d+/)
  })
})

describe('the TypeScript CI job', () => {
  it('removes the Node.js pin of pnpm before the install, so pnpm runs on the Node.js of the lane', () => {
    const pin = steps.findIndex(step =>
      step.includes("sed -i '/^useNodeVersion:/d' pnpm-workspace.yaml"),
    )
    const install = steps.findIndex(step => step.includes('pnpm install'))
    assert.ok(pin >= 0 && pin < install, 'a step before pnpm install removes useNodeVersion')
    // The sed removes each pin only when the pin has this form.
    const pins = read('pnpm-workspace.yaml')
      .split('\n')
      .filter(line => /use-?node-?version/i.test(line) && !line.trimStart().startsWith('#'))
    for (const line of pins) assert.match(line, /^useNodeVersion:/)
  })

  it('installs the major of the previous lane of each framework in the package that tests it', () => {
    const lines = workflow.split('\n')
    for (const [key, packages] of Object.entries(FRAMEWORKS)) {
      for (const { dir, name } of packages) {
        const add = `pnpm --filter ${manifest(dir).name} add --save-dev `
        const line = lines.find(text => text.trim().startsWith(add)) ?? ''
        const version = `${key.toUpperCase()}_VERSION`
        assert.ok(workflow.includes(`${version}: \${{ matrix.${key} }}\n`), version)
        assert.ok(line.includes(`"${name}@^\${${version}}"`), `${add}"${name}@^…"`)
      }
    }
  })

  it('compares the versions with the lane in its last step, through pnpm', () => {
    const last = steps.at(-1) ?? ''
    assert.match(last, /LANE: \$\{\{ matrix\.lane \}\}\n/)
    assert.match(last, /run: pnpm exec node scripts\/typescript-lane\.mjs \$\{LANE\}\s*$/)
  })
})
