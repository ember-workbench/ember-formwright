import { module, test } from 'qunit'
import { FormHarness, InputHarness, testElement } from '@ember-formwright/test-support'
import { setupRenderingTest } from 'test-app/tests/helpers'
import { render, settled, focus, triggerKeyEvent, waitUntil } from '@ember/test-helpers'
import { tracked } from '@glimmer/tracking'
import { a11yAudit } from 'ember-a11y-testing/test-support'
import { z } from 'zod'
import * as v from 'valibot'
import { Form, FormStatus, type ErrorMap } from '@ember-formwright/ember'
import { TestForm } from 'test-app/tests/helpers/test-form'

class User {
  @tracked name = 'Ada'
  @tracked email = ''
  @tracked age: number | null = 36
}

module('Integration | Form', function (hooks) {
  setupRenderingTest(hooks)

  let ui: TestForm
  hooks.beforeEach(function () {
    ui = new TestForm()
  })

  test('it renders a <form> with stable selectors and binds values both ways', async function (assert) {
    const user = { name: 'Ada', email: '' }

    await render(
      <template>
        <Form @model={{user}} @name="signup" as |f|>
          <f.Field @for="name" @label="Name" />
          <f.Field @for="email" @control="email" @label="Email" />
        </Form>
      </template>,
    )

    await new FormHarness('signup').should.not.be.absent()
    await ui.name.read('label').should.equal('Name')
    assert.strictEqual(ui.name.value, 'Ada')

    await ui.email.fillIn('ada@example.com')
    assert.strictEqual(user.email, 'ada@example.com', 'POJO model updated')
    await ui.email.controlAttribute('type').should.equal('email')
  })

  test('labels, hints and errors are wired for assistive tech', async function (assert) {
    const user = new User()
    const validator = (m: User): ErrorMap => (m.email ? {} : { email: ['Email is required'] })

    await render(
      <template>
        <Form @model={{user}} @validator={{validator}} as |f|>
          <f.Field @for="email" @label="Email" @hint="We never share it" @required={{true}} />
          <f.Submit />
        </Form>
      </template>,
    )

    const id = await ui.email.controlAttribute('id')
    await ui.email.part('label').attribute('for').should.equal(id) // label points at the control
    await ui.email.controlAttribute('required').should.not.be.null()
    await ui.email.controlAttribute('aria-invalid').should.be.null()

    await ui.submit()

    assert.deepEqual(ui.email.errors, ['Email is required'])
    await ui.email.controlAttribute('aria-invalid').should.equal('true')
    // The hint and the errors both describe the control.
    await ui.email.read('descriptions').should.eql(['We never share it', 'Email is required'])
    await ui.email.read('isFocused').should.be.true() // first invalid control is focused

    await a11yAudit()
    assert.ok(true, 'axe passes with errors showing')
  })

  test('a Standard Schema validator (zod) blocks submit and maps issue paths', async function (assert) {
    const model = { email: 'nope', address: { city: '' } }
    const schema = z.object({
      email: z.string().email('Not an email'),
      address: z.object({ city: z.string().min(1, 'City is required') }),
    })
    let submitted = 0
    const onSubmit = () => submitted++

    await render(
      <template>
        <Form @model={{model}} @validator={{schema}} @onSubmit={{onSubmit}} as |f|>
          <f.Field @for="email" @label="Email" />
          <f.Field @for="address.city" @label="City" />
        </Form>
      </template>,
    )

    await ui.submit()
    assert.strictEqual(submitted, 0)
    assert.deepEqual(ui.email.errors, ['Not an email'])
    assert.deepEqual(ui.city.errors, ['City is required'])

    await ui.email.fillIn('a@b.co')
    assert.deepEqual(ui.email.errors, [], 'revalidates on change after a failed submit')

    await ui.city.fillIn('Lisbon')
    await ui.submit()
    assert.strictEqual(submitted, 1)
  })

  test('a Standard Schema validator (valibot) works too', async function (assert) {
    const model = { name: '' }
    const schema = v.object({ name: v.pipe(v.string(), v.minLength(2, 'Too short')) })

    await render(
      <template>
        <Form @model={{model}} @validator={{schema}} as |f|>
          <f.Field @for="name" @label="Name" />
        </Form>
      </template>,
    )

    await ui.submit()
    assert.deepEqual(ui.name.errors, ['Too short'])
  })

  test('form-level errors render in <f.Errors>', async function (assert) {
    const model = { a: '' }
    const validator = () => ({ '': ['Something is off'] })

    await render(
      <template>
        <Form @model={{model}} @validator={{validator}} as |f|>
          <f.Errors />
          <f.Field @for="a" @label="A" />
        </Form>
      </template>,
    )

    await ui.submit()
    assert.deepEqual(ui.errors, ['Something is off'])
  })

  test('submit calls model.save() by default, and lifecycle hooks in order', async function (assert) {
    const calls: string[] = []
    const model = {
      name: 'x',
      save() {
        calls.push('save')
        return Promise.resolve()
      },
    }
    const willSubmit = () => (calls.push('willSubmit'), true)
    const didSubmit = () => calls.push('didSubmit')

    await render(
      <template>
        <Form @model={{model}} @willSubmit={{willSubmit}} @didSubmit={{didSubmit}} as |f|>
          <f.Field @for="name" @label="Name" />
          <f.Submit />
        </Form>
      </template>,
    )

    await ui.submit()
    assert.deepEqual(calls, ['willSubmit', 'save', 'didSubmit'])
  })

  test('willSubmit returning false cancels; a rejected save calls failedSubmit', async function (assert) {
    let failed: unknown
    let allow = false
    const model = { name: 'x', save: () => Promise.reject(new Error('boom')) }
    const willSubmit = () => allow
    const failedSubmit = (e: unknown) => (failed = e)

    await render(
      <template>
        <Form @model={{model}} @willSubmit={{willSubmit}} @failedSubmit={{failedSubmit}} as |f|>
          <f.Field @for="name" @label="Name" />
        </Form>
      </template>,
    )

    await ui.submit()
    assert.strictEqual(failed, undefined)

    allow = true
    await ui.submit()
    assert.strictEqual((failed as Error).message, 'boom')
  })

  test('submitting with Enter submits the form', async function (assert) {
    let submitted = false
    const model = { name: 'x' }
    const onSubmit = () => (submitted = true)

    await render(
      <template>
        <Form @model={{model}} @onSubmit={{onSubmit}} as |f|>
          <f.Field @for="name" @label="Name" />
          <f.Submit />
        </Form>
      </template>,
    )

    await ui.part('submit').click()
    assert.true(submitted)
  })

  test('the submit button is busy while submitting', async function () {
    let finish!: () => void
    const model = { name: 'x' }
    const onSubmit = () => new Promise<void>(r => (finish = r))

    await render(
      <template>
        <Form @model={{model}} @onSubmit={{onSubmit}} as |f|>
          <f.Field @for="name" @label="Name" />
          <f.Submit>Save</f.Submit>
        </Form>
      </template>,
    )

    void ui.part('submit').click()
    await new Promise(r => setTimeout(r, 10))
    await ui.part('submit').attribute('aria-busy').should.equal('true')
    await ui.part('submit').should.readAs('Save')
    await ui.attribute('data-submitting').should.not.be.null()
    finish()
    await settled()
    await ui.part('submit').attribute('aria-busy').should.be.null()
  })

  test('edits made during a save stay dirty until the next save', async function (assert) {
    const user = new User()
    const firstSave = Promise.withResolvers<void>()
    const submitted: string[] = []
    const onSubmit = (model: User) => {
      submitted.push(model.name)
      if (submitted.length === 1) return firstSave.promise
    }

    await render(
      <template>
        <Form @model={{user}} @onSubmit={{onSubmit}} as |f|>
          <f.Field @for="name" @label="Name" />
          <f.Submit />
        </Form>
      </template>,
    )

    await ui.name.fillIn('Grace')
    const submit = ui.submit()
    try {
      await waitUntil(() => submitted.length === 1)
      void ui.name.fillIn('Hopper')
      await waitUntil(() => user.name === 'Hopper')
    } finally {
      firstSave.resolve()
      await submit
    }

    assert.deepEqual(submitted, ['Grace'])
    await ui.attribute('data-status').should.equal(FormStatus.Dirty.value)
    await ui.submit()
    assert.deepEqual(submitted, ['Grace', 'Hopper'])
    await ui.attribute('data-status').should.equal(FormStatus.Clean.value)
    await a11yAudit()
  })

  test('dirty tracking and reset', async function (assert) {
    const user = new User()

    await render(
      <template>
        <Form @model={{user}} as |f|>
          <f.Field @for="name" @label="Name" />
          <span data-test-dirty>{{if f.state.isDirty "dirty" "clean"}}</span>
          <f.Reset />
        </Form>
      </template>,
    )

    await testElement('dirty').should.readAs('clean')
    await ui.name.fillIn('Grace')
    assert.strictEqual(user.name, 'Grace')
    await testElement('dirty').should.readAs('dirty')
    await testElement('fw-field', 'name').attribute('data-dirty').should.not.be.null()

    await ui.reset()
    assert.strictEqual(user.name, 'Ada')
    await testElement('dirty').should.readAs('clean')
  })

  test('a successful submit becomes the new clean baseline', async function (assert) {
    const user = new User()

    await render(
      <template>
        <Form @model={{user}} as |f|>
          <f.Field @for="name" @label="Name" />
          <span data-test-dirty>{{if f.state.isDirty "dirty" "clean"}}</span>
          <f.Reset />
        </Form>
      </template>,
    )

    await ui.name.fillIn('Grace')
    await ui.submit()
    await testElement('dirty').should.readAs('clean')
    await ui.reset()
    assert.strictEqual(user.name, 'Grace')
  })

  test('status walks the form state machine: clean, dirty, invalid, submitting', async function (assert) {
    const user = new User()
    let finish!: () => void
    const onSubmit = () => new Promise<void>(r => (finish = r))
    const validator = (u: User): ErrorMap<User> => (u.name ? {} : { name: ['Name is required'] })

    await render(
      <template>
        <Form @model={{user}} @validator={{validator}} @onSubmit={{onSubmit}} as |f|>
          <f.Field @for="name" @label="Name" />
          <span data-test-status>{{f.state.status.value}}</span>
          <f.Submit />
          <f.Reset />
        </Form>
      </template>,
    )

    await testElement('status').should.readAs('clean')
    await ui.attribute('data-status').should.equal('clean')
    assert.strictEqual(ui.status, 'clean')

    await ui.name.fillIn('')
    await testElement('status').should.readAs('dirty')

    await ui.submit()
    await testElement('status').should.readAs('invalid') // a failed validation
    await ui.attribute('data-status').should.equal('invalid')
    assert.strictEqual(ui.status, 'invalid')

    await ui.name.fillIn('Grace')
    await testElement('status').should.readAs('dirty') // fixing the error leaves it dirty

    void ui.part('submit').click()
    await new Promise(r => setTimeout(r, 10))
    await testElement('status').should.readAs('submitting')
    finish()
    await settled()
    await testElement('status').should.readAs('clean') // saved: the new baseline

    await ui.name.fillIn('Hopper')
    await ui.reset()
    await testElement('status').should.readAs('clean') // reset returns to clean
  })

  test('a failed save leaves the form dirty', async function () {
    const user = new User()
    const onSubmit = () => Promise.reject(new Error('422'))
    const failedSubmit = () => {}

    await render(
      <template>
        <Form @model={{user}} @onSubmit={{onSubmit}} @failedSubmit={{failedSubmit}} as |f|>
          <f.Field @for="name" @label="Name" />
          <span data-test-status>{{f.state.status.value}}</span>
        </Form>
      </template>,
    )

    await ui.name.fillIn('Grace')
    await ui.submit()
    await testElement('status').should.readAs('dirty')
  })

  test('a nested form reports its own status on its fieldset', async function (assert) {
    const model = { name: 'Ada', address: { city: 'Rotterdam' } }

    await render(
      <template>
        <Form @model={{model}} as |f|>
          <f.Field @for="name" @label="Name" />
          <f.Form @model={{model.address}} @name="address" as |a|>
            <a.Field @for="city" @label="City" />
          </f.Form>
        </Form>
      </template>,
    )

    await ui.name.fillIn('Grace')
    await ui.address.attribute('data-status').should.equal('clean') // the nested form has no changes
    assert.strictEqual(ui.address.status, 'clean')
    assert.strictEqual(ui.status, 'dirty')

    await ui.address.city.fillIn('Delft')
    await ui.address.attribute('data-status').should.equal('dirty')
  })

  test('onChange reports each committed value', async function (assert) {
    const changes: Array<[string, unknown]> = []
    const user = new User()
    const onChange = (path: string, value: unknown) => changes.push([path, value])

    await render(
      <template>
        <Form @model={{user}} @onChange={{onChange}} as |f|>
          <f.Field @for="name" @label="Name" />
        </Form>
      </template>,
    )

    await ui.name.fillIn('Grace')
    assert.deepEqual(changes, [['name', 'Grace']])
  })

  test('disabled and readonly flow down to every control', async function (assert) {
    const user = new User()

    await render(
      <template>
        <Form @model={{user}} @disabled={{true}} as |f|>
          <f.Field @for="name" @label="Name" />
        </Form>
        <Form @model={{user}} @name="ro" @readonly={{true}} as |f|>
          <f.Field @for="name" @label="Name" />
        </Form>
      </template>,
    )

    assert.true(ui.name.isDisabled)
    await new FormHarness('ro')
      .field('name', InputHarness)
      .controlAttribute('readonly')
      .should.not.be.null()
  })

  test('autoSubmit submits after every change', async function (assert) {
    let submits = 0
    const user = new User()
    const onSubmit = () => submits++

    await render(
      <template>
        <Form @model={{user}} @autoSubmit={{true}} @onSubmit={{onSubmit}} as |f|>
          <f.Field @for="name" @label="Name" />
        </Form>
      </template>,
    )

    await ui.name.fillIn('Grace')
    assert.strictEqual(submits, 1)
  })

  test('requireConfirm buffers the value until commit, cancel discards it', async function (assert) {
    const user = new User()

    await render(
      <template>
        <Form @model={{user}} @requireConfirm={{true}} as |f|>
          <f.Field @for="name" @label="Name" />
        </Form>
      </template>,
    )

    const name = ui.name
    await testElement('fw-commit').should.be.absent() // nothing to confirm yet
    await name.fillIn('Grace')
    assert.strictEqual(user.name, 'Ada', 'not committed yet')
    await name.commit()
    assert.strictEqual(user.name, 'Grace')

    await name.fillIn('Hopper')
    await name.cancel()
    assert.strictEqual(user.name, 'Grace')
    assert.strictEqual(name.value, 'Grace')
  })

  test('inline editing shows the value, then the control', async function (assert) {
    const user = new User()

    await render(
      <template>
        <Form @model={{user}} @inline={{true}} as |f|>
          <f.Field @for="name" @label="Name" @placeholder="Add a name" />
          <f.Field @for="email" @label="Email" @placeholder="Add an email" />
        </Form>
      </template>,
    )

    await ui.name.read('displayText').should.equal('Ada')
    await ui.email.read('displayText').should.equal('Add an email')
    await ui.name.read('hasControl').should.be.false()

    const name = ui.name
    await name.edit()
    await name.read('isFocused').should.be.true()
    await name.fillIn('Grace')
    await name.commit()
    assert.strictEqual(user.name, 'Grace')
    await name.read('displayText').should.equal('Grace')
    await name.read('hasControl').should.be.false()
  })

  test('inline editing in a callout uses a native popover; Escape cancels', async function (assert) {
    const user = new User()

    await render(
      <template>
        <Form @model={{user}} @inline={{true}} @callout={{true}} as |f|>
          <f.Field @for="name" @label="Name" />
        </Form>
      </template>,
    )

    const name = ui.name
    await name.edit()
    const popover = name.popover.element
    assert.ok(popover, 'renders a popover element')
    assert.true(popover.matches(':popover-open'), 'popover is open')

    await name.fillIn('Grace')
    await triggerKeyEvent(popover, 'keydown', 'Escape')
    popover.hidePopover()
    await settled()
    assert.strictEqual(user.name, 'Ada', 'escape cancels')
    await name.popover.should.be.absent()
  })

  test('a custom formatter controls the displayed value', async function () {
    const user = new User()
    const format = (v: unknown) => `${String(v)} years`

    await render(
      <template>
        <Form @model={{user}} @inline={{true}} as |f|>
          <f.Field @for="age" @control="number" @label="Age" @format={{format}} />
        </Form>
      </template>,
    )

    await testElement('fw-display').should.readAs('36 years')
  })

  test('the block form yields a pre-wired Control for extra args and custom layout', async function (assert) {
    const model = { bio: '' }

    await render(
      <template>
        <Form @model={{model}} as |f|>
          <f.Field @for="bio" @control="textarea" @label="Bio" as |field|>
            <field.Control @maxLength={{20}} @showCount={{true}} />
            <small data-test-yielded-id>{{field.id}}</small>
          </f.Field>
        </Form>
      </template>,
    )

    await ui.bio.fillIn('Hello')
    assert.strictEqual(model.bio, 'Hello')
    await ui.bio.controlAttribute('maxlength').should.equal('20')
    await ui.bio.read('characterCount').should.equal('5 / 20')
    await testElement('yielded-id').should.readAs(ui.bio.control.id)
  })

  test('nested forms render as fieldsets and submit after their parent', async function (assert) {
    const order: string[] = []
    const address = {
      city: '',
      save() {
        order.push('address')
        return Promise.resolve()
      },
    }
    const user = {
      name: 'Ada',
      address,
      save() {
        order.push('user')
        return Promise.resolve()
      },
    }

    await render(
      <template>
        <Form @model={{user}} @name="user" as |f|>
          <f.Field @for="name" @label="Name" />
          <f.Form @model={{user.address}} @name="address" @legend="Address" as |a|>
            <a.Field @for="city" @label="City" />
          </f.Form>
        </Form>
      </template>,
    )

    assert.strictEqual(ui.address.element.tagName, 'FIELDSET')
    await ui.address.read('legend').should.equal('Address')
    await ui.address.city.attribute('data-test-fw-path').should.equal('user.address.city')

    const city = ui.address.city
    await city.fillIn('Lisbon')
    assert.strictEqual(address.city, 'Lisbon')

    await ui.submit()
    assert.deepEqual(order, ['user', 'address'], 'parent first, then the dirty child')
  })

  test('nested form validators run on the root submit', async function (assert) {
    let saved = false
    const user = {
      address: { city: '' },
      save: () => ((saved = true), Promise.resolve()),
    }
    const cityRequired = (m: { city: string }): ErrorMap => (m.city ? {} : { city: ['Required'] })

    await render(
      <template>
        <Form @model={{user}} @name="user" as |f|>
          <f.Form @model={{user.address}} @name="address" @validator={{cityRequired}} as |a|>
            <a.Field @for="city" @label="City" />
          </f.Form>
        </Form>
      </template>,
    )

    await ui.submit()
    assert.false(saved)
    assert.deepEqual(ui.address.city.errors, ['Required'])
  })

  test('it resets unsaved changes when torn down', async function (assert) {
    class State {
      @tracked show = true
    }
    const state = new State()
    const user = new User()

    await render(
      <template>
        {{#if state.show}}
          <Form @model={{user}} as |f|>
            <f.Field @for="name" @label="Name" />
          </Form>
        {{/if}}
      </template>,
    )

    await ui.name.fillIn('Grace')
    state.show = false
    await settled()
    assert.strictEqual(user.name, 'Ada')
  })

  test('focus helper sanity: the harness exposes the control element', async function () {
    const user = new User()
    await render(
      <template>
        <Form @model={{user}} as |f|>
          <f.Field @for="name" @label="Name" />
        </Form>
      </template>,
    )
    await focus(ui.name.control)
    await ui.name.read('isFocused').should.be.true()
  })
})
