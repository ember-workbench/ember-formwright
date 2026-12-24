import { module, test } from 'qunit'
import { setupApplicationTest } from 'docs-app/tests/helpers'
import { visit, waitFor, currentURL } from '@ember/test-helpers'
import { GuidePageHarness } from 'docs-app/tests/harnesses/guide-page'

/** Every guide page, as `<folder>/<page>.md`; each must render without an error. */
const PAGES = [
  'getting-started/introduction.md',
  'getting-started/usage.md',
  'getting-started/copy.md',
  'accessibility/overview.md',
  'accessibility/testing.md',
  'internationalization/translation.md',
  'internationalization/catalogs.md',
  'building-forms/forms.md',
  'building-forms/fields.md',
  'building-forms/layouts.md',
  'building-forms/validation.md',
  'building-forms/nested-forms.md',
  'building-forms/lists.md',
  'schema-forms/overview.md',
  'schema-forms/hints-and-overrides.md',
  'schema-forms/logic.md',
  'controls/built-in-controls.md',
  'controls/custom-controls.md',
  'controls/power-select.md',
  'controls/date-picker.md',
  'controls/phone.md',
  'controls/file-upload.md',
  'controls/rich-text.md',
  'going-further/data-layers.md',
  'going-further/changesets.md',
  'going-further/idempotency.md',
  'going-further/idempotency-servers.md',
  'going-further/millwork.md',
  'going-further/theming.md',
  'going-further/button-icons.md',
  'going-further/testing.md',
  'reference/api.md',
]

module('Acceptance | guide pages', function (hooks) {
  setupApplicationTest(hooks)

  for (const page of PAGES) {
    test(`${page} renders`, async function (assert) {
      await visit(`/${page}`)
      await waitFor('.guide-prose h1, .guide-error', { timeout: 15000 })
      const guide = new GuidePageHarness()
      const error = await guide.error()
      assert.notOk(error, `page error: ${error}`)
      assert.strictEqual(await guide.title.self.count(), 1, await guide.summary())
      // Every section heading links to itself, so it can be shared.
      await guide.unlinkedHeadings().should.eql([])
      // Every <Example> on the page found its file.
      await guide.examplesWithoutPreview().should.eql([])
    })
  }

  // Each problem of the Idempotency Protocol has the URL of a section of this page as its type.
  test('going-further/idempotency.md has a section for each problem type', async function () {
    await visit('/going-further/idempotency.md')
    await waitFor('.guide-prose h1', { timeout: 15000 })
    const guide = new GuidePageHarness()
    for (const name of ['missing-key', 'invalid-key', 'in-progress', 'key-reused']) {
      await guide.section(name).should.not.be.absent()
    }
  })

  // Shipped READMEs link here; the page moved to the Internationalization section.
  test('going-further/translation.md redirects to its new path', async function (assert) {
    await visit('/going-further/translation.md')
    assert.strictEqual(currentURL(), '/internationalization/translation.md')
    await waitFor('.guide-prose h1', { timeout: 15000 })
    await new GuidePageHarness().title.should.readAs('Translation')
  })
})
