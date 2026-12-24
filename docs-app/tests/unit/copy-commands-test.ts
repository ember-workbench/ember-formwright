import { module, test } from 'qunit'

/**
 * A guide page that installs a package of components also gives the other way in:
 * `npx ember-formwright add`, the CLI that copies the source into the app
 * (getting-started/copy.md). These tests hold the pages to the CLI's manifest
 * (packages/cli/registry, which `pnpm build` writes).
 */
interface Manifest {
  items: Record<string, { package: string }>
}

const pages = import.meta.glob<string>('../../app/templates/**/*.md', {
  query: '?raw',
  import: 'default',
  eager: true,
})
const manifests = Object.values(
  import.meta.glob<Manifest>('../../../packages/cli/registry/manifest.json', {
    import: 'default',
    eager: true,
  }),
)

/** The packages that a page's install commands add. */
const installed = (source: string): string[] =>
  [...source.matchAll(/(?:npm install|pnpm add)((?: [^\s`]+)+)/g)].flatMap(match =>
    match[1]!.trim().split(/\s+/),
  )

/** The names in each copy command. Flags and placeholders are not names. */
const copyCommands = (source: string): string[][] =>
  [...source.matchAll(/npx ember-formwright add ([^\n`]+)/g)].map(match =>
    match[1]!.split(/\s+/).filter(arg => /^[a-z][a-z-]*$/.test(arg)),
  )

module('Unit | copy commands', function () {
  test('the CLI’s manifest is built', function (assert) {
    assert.strictEqual(manifests.length, 1, 'run `pnpm build` to write packages/cli/registry')
  })

  test('each page that installs a package of components has its copy command', function (assert) {
    const items = Object.entries(manifests[0]?.items ?? {})
    const copied = new Set(items.map(([, item]) => item.package))
    let checked = 0
    for (const [path, source] of Object.entries(pages)) {
      const packages = installed(source).filter(name => copied.has(name))
      if (packages.length === 0) continue
      checked++
      const names = copyCommands(source).flat()
      for (const name of packages) {
        const ofPackage = items.filter(([, item]) => item.package === name).map(([item]) => item)
        assert.true(
          names.some(item => ofPackage.includes(item)),
          `${path} installs ${name}, but has no copy command for it`,
        )
      }
    }
    assert.true(checked >= 8, `checked ${checked} pages`)
  })

  test('each copy command names components that the CLI has', function (assert) {
    const items = new Set(Object.keys(manifests[0]?.items ?? {}))
    let commands = 0
    for (const [path, source] of Object.entries(pages)) {
      for (const names of copyCommands(source)) {
        commands++
        for (const name of names) assert.true(items.has(name), `${path}: no component "${name}"`)
      }
    }
    assert.true(commands > 0, 'no page has a copy command')
  })
})
