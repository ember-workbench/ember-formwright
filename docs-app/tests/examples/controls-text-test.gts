import { module, test } from 'qunit'
import { setupRenderingTest } from 'docs-app/tests/helpers'
import { a11yAudit } from 'ember-a11y-testing/test-support'
import { render } from '@ember/test-helpers'
import { FormHarness, InputHarness, field } from '@ember-formwright/test-support'
import TextControls, { createModel } from 'docs-app/examples/controls-text'

class PersonHarness extends FormHarness {
  static formName = 'person'
  @field(InputHarness) declare email: InputHarness
  @field(InputHarness) declare meeting: InputHarness
  @field(InputHarness) declare birthday: InputHarness
  @field(InputHarness) declare color: InputHarness
}

module('Example | controls-text', function (hooks) {
  setupRenderingTest(hooks)

  test('each control is the matching native input', async function (assert) {
    const model = createModel()
    await render(<template><TextControls @model={{model}} /></template>)
    const person = new PersonHarness()

    await person.email.controlAttribute('type').should.equal('email')
    await person.meeting.controlAttribute('type').should.equal('datetime-local')
    await person.birthday.fillIn('1815-12-10')
    assert.strictEqual(model.birthday, '1815-12-10')
    await person.meeting.fillIn('2026-07-04T09:30')
    assert.strictEqual(new Date(model.meeting).getTime(), new Date('2026-07-04T09:30').getTime())
    await person.color.read('value').should.equal('#4f46e5')
    await a11yAudit()
  })
})
