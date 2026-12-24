// The registry of this repo: copy.config.json gives each component of Formwright, and a copy
// of each one has every file that it imports.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { buildRegistry } from '../lib/build-registry.mjs'
import { run } from '../lib/copy.mjs'

const pkg = join(dirname(fileURLToPath(import.meta.url)), '..')
const outDir = mkdtempSync(join(tmpdir(), 'formwright-registry-'))
const manifest = buildRegistry({ configFile: join(pkg, 'copy.config.json'), outDir })

test('the registry has the components, the controls and the add-on controls', () => {
  for (const name of ['form', 'field', 'list', 'button', 'input', 'select', 'checkbox']) {
    assert.ok(manifest.items[name], name)
  }
  for (const name of ['layouts', 'power-select', 'power-calendar', 'maskito', 'phone', 'tiptap']) {
    assert.ok(manifest.items[name], name)
  }
  for (const name of ['file-upload', 'schema-form', 'schema-fields']) {
    assert.ok(manifest.items[name], name)
  }
  assert.equal(manifest.command, 'ember-formwright')
  assert.equal(
    manifest.version,
    JSON.parse(readFileSync(join(pkg, 'package.json'), 'utf8')).version,
  )
})

test('each file of each item is in the registry', () => {
  for (const [name, item] of Object.entries(manifest.items)) {
    for (const file of item.files)
      assert.ok(existsSync(join(outDir, 'files', file)), `${name}: ${file}`)
    for (const other of item.registryDependencies)
      assert.ok(manifest.items[other], `${name}: ${other}`)
    for (const dependency of item.dependencies) {
      assert.ok(manifest.dependencies[dependency], `${name}: ${dependency}`)
    }
  }
})

test('the add-on controls install @ember-formwright/ember at the version of this release', () => {
  assert.ok(manifest.items['power-select'].dependencies.includes('@ember-formwright/ember'))
  assert.equal(manifest.dependencies['@ember-formwright/ember'], `^${manifest.version}`)
})

test('add form copies the form and the components that it uses into app/formwright', async () => {
  const cwd = mkdtempSync(join(tmpdir(), 'formwright-app-'))
  writeFileSync(join(cwd, 'package.json'), JSON.stringify({ name: 'my-app' }))
  const installs = []
  const code = await run(['add', 'form'], {
    cwd,
    registryDir: outDir,
    isTTY: false,
    stdout: () => {},
    stderr: () => {},
    install: (pm, specs) => installs.push({ pm, specs }),
  })
  assert.equal(code, 0)
  for (const file of ['components/form.gts', 'components/field.gts', 'controls/input.gts']) {
    assert.equal(
      readFileSync(join(cwd, 'app/formwright', file), 'utf8'),
      readFileSync(join(outDir, 'files', file), 'utf8'),
      file,
    )
  }
  assert.ok(existsSync(join(cwd, 'formwright.json')))
  assert.equal(installs[0].pm, 'npm')
  assert.ok(installs[0].specs.some(spec => spec.startsWith('@switchyard-ts/core@')))
})
