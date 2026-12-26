import { module, test } from 'qunit'
import { setupRenderingTest } from 'docs-app/tests/helpers'
import { a11yAudit } from 'ember-a11y-testing/test-support'
import { findAll, render } from '@ember/test-helpers'
import { CommitFlow } from 'docs-app/components/commit-flow'
import { CommitFlowHarness } from 'docs-app/tests/harnesses/commit-flow'

module('Integration | CommitFlow', function (hooks) {
  setupRenderingTest(hooks)

  let flow: CommitFlowHarness
  hooks.beforeEach(async function () {
    await render(<template><CommitFlow /></template>)
    flow = new CommitFlowHarness()
  })

  test('starts on the default data layer, in a form, clean', async function () {
    await flow.setting('layer', 'default').attribute('aria-checked').should.equal('true')
    await flow.setting('mode', 'form').attribute('aria-checked').should.equal('true')
    await flow.current.should.readAs('Clean')
    await flow.status.text().should.include("status: 'clean'")
    await flow.lane('draft').should.be.absent() // no draft outside inline mode
    await flow.lane('pending').text().should.include('Model')
    await flow.laneValue('pending').should.readAs('Ada') // by default the model itself holds the value
    await flow.lane('saved').text().should.include('Baseline')
    await flow.backButton.isDisabled().should.be.true()
    await a11yAudit()
  })

  test('default commit: dirty, submitting, then clean on a new baseline', async function () {
    await flow.next()
    await flow.current.should.readAs('Dirty')
    await flow.status.text().should.include('isDirty: true')
    await flow.laneValue('pending').should.readAs('Grace')
    await flow.caption.text().should.include("set(model, 'name', 'Grace')")

    await flow.next()
    await flow.current.should.readAs('Submitting')
    await flow.ui('submit').hasClass('is-pressed').should.be.true()
    await flow.ui('submit').should.readAs('Saving…')
    await flow.caption.text().should.include('model.save()')

    await flow.next()
    await flow.current.should.readAs('Clean')
    await flow.laneValue('saved').should.readAs('Grace')
    await flow.caption.text().should.include('new baseline')
    await flow.nextButton.isDisabled().should.be.true() // the last step
  })

  test('default roll back: Reset writes the baseline back', async function () {
    await flow.choose(['scenario', 'rollback'])

    await flow.next()
    await flow.next()
    await flow.current.should.readAs('Clean')
    await flow.caption.text().should.include('baseline')
    await flow.laneValue('field').should.readAs('Ada')
    await flow.laneValue('pending').should.readAs('Ada') // the baseline is back on the model
  })

  test('WarpDrive invalid submit: invalid, fixed, then saved', async function () {
    await flow.choose(['layer', 'warp-drive'], ['scenario', 'invalid'])

    await flow.next()
    await flow.current.should.readAs('Dirty')
    await flow.caption.text().should.include("record.name = ''")

    await flow.next()
    await flow.current.should.readAs('Invalid')
    await flow.status.text().should.include('isValid: false')
    await flow.ui('error').should.readAs('Name is required')
    await flow.laneValue('saved').should.readAs('Ada') // nothing reached the server

    await flow.next()
    await flow.current.should.readAs('Dirty') // fixing the error leaves it dirty
    await flow.ui('error').should.be.absent()
    await flow.caption.text().should.include('re-validates')

    await flow.next()
    await flow.current.should.readAs('Submitting')
    await flow.caption.text().should.include('record.save()')

    await flow.next()
    await flow.current.should.readAs('Clean')
    await flow.laneValue('saved').should.readAs('Grace')
  })

  test('a failed save, with each data layer', async function () {
    await flow.choose(['layer', 'changeset'], ['scenario', 'failed'])

    await flow.next()
    await flow.next()
    await flow.next()
    await flow.current.should.readAs('Dirty') // a failed save stays dirty
    await flow.laneValue('pending').should.readAs('Grace') // the edit stays in the changeset
    await flow.laneValue('saved').should.readAs('Ada') // the model is put back
    await flow.caption.text().should.include('puts Ada back on the model')

    await flow.choose(['layer', 'warp-drive'])
    await flow.next()
    await flow.next()
    await flow.next()
    await flow.ui('error').should.readAs('Name is taken') // server errors show on the field
    await flow.caption.text().should.include('record.errors')

    await flow.choose(['layer', 'default'])
    await flow.next()
    await flow.next()
    await flow.next()
    await flow.laneValue('pending').should.readAs('Grace') // the model still holds the edit
    await flow.laneValue('saved').should.readAs('Ada') // the baseline has not moved
  })

  test('inline with ember-changeset: a draft is still clean, commit makes it dirty', async function () {
    await flow.choose(['mode', 'inline'], ['layer', 'changeset'])
    await flow.ui('display').should.readAs('Ada')
    await flow.ui('input').should.be.absent() // not editing yet

    await flow.next()
    await flow.current.should.readAs('Clean') // nothing has reached the changeset
    await flow.laneValue('draft').should.readAs('Grace')
    await flow.laneValue('pending').should.be.absent()
    await flow.ui('input').should.readAs('Grace')
    await flow.ui('commit').should.not.be.absent()

    await flow.next()
    await flow.current.should.readAs('Dirty')
    await flow.laneValue('pending').should.readAs('Grace')
    await flow.caption.text().should.include("changeset.set('name', 'Grace')")
    await flow.ui('pressed').should.readAs('✓')

    await flow.next()
    await flow.current.should.readAs('Submitting')
    await flow.caption.text().should.include('changeset.save()')

    await flow.next()
    await flow.current.should.readAs('Clean')
    await flow.laneValue('saved').should.readAs('Grace')
  })

  test('inline roll back: Cancel drops a draft, Reset rolls back a commit', async function () {
    await flow.choose(['mode', 'inline'], ['layer', 'changeset'])
    await flow.choose(['scenario', 'rollback'])

    await flow.next()
    await flow.next()
    await flow.current.should.readAs('Clean')
    await flow.ui('pressed').should.readAs('✕')
    await flow.laneValue('draft').should.be.absent()

    await flow.next()
    await flow.next()
    await flow.current.should.readAs('Dirty')

    await flow.next()
    await flow.current.should.readAs('Clean')
    await flow.caption.text().should.include('changeset.rollback()')
    await flow.laneValue('pending').should.be.absent()
    await a11yAudit()
  })

  test('Back steps backwards, and changing a setting starts over', async function () {
    await flow.next()
    await flow.back()
    await flow.current.should.readAs('Clean')

    await flow.next()
    await flow.choose(['layer', 'warp-drive'])
    await flow.current.should.readAs('Clean')
    await flow.laneValue('field').should.readAs('Ada')
  })

  test('an arrow shows the move of the value between two lanes', async function (assert) {
    const arrows = () => findAll('.flow-arrow').map(arrow => arrow.className)
    await flow.choose(['scenario', 'failed'])
    assert.deepEqual(arrows(), ['flow-arrow is-idle', 'flow-arrow is-idle'], 'none after the last')
    await flow.next()
    assert.deepEqual(arrows(), ['flow-arrow is-forward', 'flow-arrow is-idle'])
    await flow.next()
    assert.deepEqual(arrows(), ['flow-arrow is-idle', 'flow-arrow is-forward'])
    await flow.next()
    assert.deepEqual(arrows(), ['flow-arrow is-idle', 'flow-arrow is-back'], 'the save failed')
  })
})
