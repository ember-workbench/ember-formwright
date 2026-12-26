import { module, test } from 'qunit'
import { setupRenderingTest } from 'docs-app/tests/helpers'
import { click, render } from '@ember/test-helpers'
import { Example } from 'docs-app/components/example'

type Hooks = Parameters<typeof setupRenderingTest>[0]

/** Gives the page a clipboard for one test. */
function useClipboard(hooks: Hooks, clipboard: () => Partial<Clipboard> | undefined) {
  hooks.beforeEach(() => {
    Object.defineProperty(navigator, 'clipboard', { configurable: true, get: clipboard })
  })
  // The own property hides the one of the prototype.
  hooks.afterEach(() => {
    Reflect.deleteProperty(navigator, 'clipboard')
  })
}

/** Clicks Copy in the Template tab. */
async function copy(): Promise<void> {
  await render(<template><Example @name="custom-rating" /></template>)
  await click('.example-tabs [role="tab"]:nth-child(2)')
  await click('.example-copy')
}

module('Integration | Example', function () {
  module('the colour scheme', function (hooks) {
    setupRenderingTest(hooks)

    test('light and dark force the scheme of the preview, and auto follows the page', async function (assert) {
      await render(<template><Example @name="custom-rating" /></template>)
      assert.dom('.example-preview').doesNotHaveAttribute('data-fw-scheme')
      await click('.example-tools [role="radio"]:nth-child(2)')
      assert.dom('.example-preview').hasAttribute('data-fw-scheme', 'light')
      await click('.example-tools [role="radio"]:nth-child(3)')
      assert.dom('.example-preview').hasAttribute('data-fw-scheme', 'dark')
      await click('.example-tools [role="radio"]:nth-child(1)')
      assert.dom('.example-preview').doesNotHaveAttribute('data-fw-scheme')
    })
  })

  module('with a clipboard', function (hooks) {
    setupRenderingTest(hooks)
    const written: string[] = []
    useClipboard(hooks, () => ({
      writeText: async text => void written.push(text),
    }))

    test('Copy writes the source, and says so', async function (assert) {
      await copy()
      assert.strictEqual(written.length, 1)
      assert.true(written[0]!.includes('class StarRating'))
      assert.dom('.example-copy').hasText('Copied ✓')
    })
  })

  module('with a clipboard that refuses', function (hooks) {
    setupRenderingTest(hooks)
    useClipboard(hooks, () => ({ writeText: () => Promise.reject(new Error('denied')) }))

    test('Copy does not say that it copied', async function (assert) {
      await copy()
      assert.dom('.example-copy').hasText('Copy')
    })
  })

  module('with no clipboard, as on a page with no HTTPS', function (hooks) {
    setupRenderingTest(hooks)
    useClipboard(hooks, () => undefined)

    test('Copy does not say that it copied', async function (assert) {
      await copy()
      assert.dom('.example-copy').hasText('Copy')
    })
  })
})
