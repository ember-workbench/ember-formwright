import { module, test } from 'qunit'
import { FormHarness, RadioHarness, testElement } from '@ember-formwright/test-support'
import { setupRenderingTest } from 'test-app/tests/helpers'
import {
  fillIn,
  render,
  rerender,
  settled,
  triggerEvent,
  triggerKeyEvent,
  waitUntil,
} from '@ember/test-helpers'
import { tracked } from '@glimmer/tracking'
import {
  Form,
  registerControl,
  runValidator,
  type ControlSignature,
  type ErrorMap,
} from '@ember-formwright/ember'
import type { TOC } from '@ember/component/template-only'
import { TestForm } from 'test-app/tests/helpers/test-form'

class User {
  @tracked name: string
  constructor(name: string) {
    this.name = name
  }
}

class Holder {
  @tracked user: User
  @tracked show = true
  constructor(user: User) {
    this.user = user
  }
}

const Describes: TOC<ControlSignature<string>> = <template>
  <output>{{@describedBy}}</output>
</template>

declare module '@ember-formwright/ember' {
  interface FormwrightControls {
    'review-fixes-group': ControlSignature<string>
    'review-fixes-single': ControlSignature<string>
  }
}

const SIZES = [
  { id: 's', label: 'Small' },
  { id: 'm', label: 'Medium' },
]

module('Integration | review fixes', function (hooks) {
  setupRenderingTest(hooks)

  let ui: TestForm
  hooks.beforeEach(function () {
    ui = new TestForm()
  })

  test('swapping @model takes a fresh baseline; reset never writes one model into another', async function (assert) {
    const ada = new User('Ada')
    const grace = new User('Grace')
    const holder = new Holder(ada)

    await render(
      <template>
        <Form @model={{holder.user}} as |f|>
          <f.Field @for="name" @label="Name" />
          <span data-test-dirty>{{if f.state.isDirty "dirty" "clean"}}</span>
          <f.Reset />
        </Form>
      </template>,
    )

    holder.user = grace
    await settled()
    await testElement('dirty').should.readAs('clean')
    await ui.name.fillIn('Hopper')
    await ui.reset()
    assert.strictEqual(grace.name, 'Grace')
    assert.strictEqual(ada.name, 'Ada')
  })

  test('autoSubmit with a slow save resubmits changes made while saving', async function (assert) {
    const sent: string[] = []
    const user = new User('a')
    const onSubmit = async (m: User) => {
      sent.push(m.name)
      await new Promise(r => setTimeout(r, 30))
    }

    await render(
      <template>
        <Form @model={{user}} @autoSubmit={{true}} @onSubmit={{onSubmit}} as |f|>
          <f.Field @for="name" @label="Name" />
          <span data-test-dirty>{{if f.state.isDirty "dirty" "clean"}}</span>
        </Form>
      </template>,
    )

    const input = ui.name.control as HTMLInputElement
    for (const value of ['b', 'bc', 'bcd']) {
      input.value = value
      input.dispatchEvent(new Event('input', { bubbles: true }))
    }
    await settled()
    assert.strictEqual(sent.at(-1), 'bcd', 'the last value is saved')
    assert.true(sent.length <= 2, 'changes during a save coalesce into one more save')
    await testElement('dirty').should.readAs('clean')
  })

  test('a second submit during async validation is ignored', async function (assert) {
    let saves = 0
    const model = { name: 'x', save: () => (saves++, Promise.resolve()) }
    const validator = async (): Promise<ErrorMap> => {
      await new Promise(r => setTimeout(r, 20))
      return {}
    }

    await render(
      <template>
        <Form @model={{model}} @validator={{validator}} as |f|>
          <f.Field @for="name" @label="Name" />
          <f.Submit />
        </Form>
      </template>,
    )

    void ui.part('submit').click()
    void ui.part('submit').click()
    await settled()
    assert.strictEqual(saves, 1)
  })

  test('readonly blocks option controls too', async function () {
    const model = { size: 's' as string | null, sizes: ['s'], pick: 's' }

    await render(
      <template>
        <Form @model={{model}} @readonly={{true}} as |f|>
          <f.Field
            @for="size"
            @control="select"
            @label="Size"
            @options={{SIZES}}
            @storeKey={{true}}
          />
          <f.Field
            @for="pick"
            @control="radio"
            @label="Pick"
            @options={{SIZES}}
            @storeKey={{true}}
          />
          <f.Field
            @for="sizes"
            @control="checkbox-group"
            @label="Sizes"
            @options={{SIZES}}
            @storeKey={{true}}
          />
        </Form>
      </template>,
    )

    await ui.size.read('isDisabled').should.be.true()
    await ui.field('pick', RadioHarness).isOptionDisabled('m').should.be.true()
    await ui.sizes.isOptionDisabled('m').should.be.true()
  })

  test('errors with no field to show them appear in <f.Errors>', async function (assert) {
    const model = { name: 'x', secret: '' }
    const validator = () => ({ secret: ['Secret is required'] })

    await render(
      <template>
        <Form @model={{model}} @validator={{validator}} as |f|>
          <f.Errors />
          <f.Field @for="name" @label="Name" />
        </Form>
      </template>,
    )

    await ui.submit()
    assert.deepEqual(ui.errors, ['Secret is required'])
  })

  test("a nested form's failedSubmit hears about its own save failing", async function (assert) {
    let childFailure: unknown
    const user = { name: 'a', address: { city: '', save: () => Promise.reject(new Error('nope')) } }
    const failedChild = (e: unknown) => (childFailure = e)
    const failedRoot = () => {}

    await render(
      <template>
        <Form @model={{user}} @failedSubmit={{failedRoot}} as |f|>
          <f.Form @model={{user.address}} @name="address" @failedSubmit={{failedChild}} as |a|>
            <a.Field @for="city" @label="City" />
          </f.Form>
        </Form>
      </template>,
    )

    await ui.address.city.fillIn('Lisbon')
    await ui.submit()
    assert.strictEqual((childFailure as Error)?.message, 'nope')
  })

  test('Field forwards @currency, @locale, @maxLength and @showCount', async function () {
    const model = { price: 5 as number | null, bio: 'hi' }

    await render(
      <template>
        <Form @model={{model}} as |f|>
          <f.Field
            @for="price"
            @control="currency"
            @label="Price"
            @currency="EUR"
            @locale="de-DE"
          />
          <f.Field
            @for="bio"
            @control="textarea"
            @label="Bio"
            @maxLength={{10}}
            @showCount={{true}}
          />
        </Form>
      </template>,
    )

    await ui.price.read('value').should.include('€')
    await ui.bio.read('characterCount').should.equal('2 / 10')
  })

  test('saving updates the baseline of fields that are not rendered', async function (assert) {
    const holder = new Holder(new User('Ada'))

    await render(
      <template>
        <Form @model={{holder.user}} as |f|>
          {{#if holder.show}}<f.Field @for="name" @label="Name" />{{/if}}
          <f.Reset />
        </Form>
      </template>,
    )

    await ui.name.fillIn('Grace')
    holder.show = false
    await settled()
    await ui.submit()
    await ui.reset()
    assert.strictEqual(holder.user.name, 'Grace')
  })

  test('swapping @model drops a pending value and the errors of the old model', async function (assert) {
    const ada = new User('Ada')
    const grace = new User('')
    const holder = new Holder(ada)
    const validator = (user: User): ErrorMap =>
      user.name.length < 5 ? { name: [`${user.name} is too short`] } : {}

    await render(
      <template>
        <Form @model={{holder.user}} @requireConfirm={{true}} @validator={{validator}} as |f|>
          <f.Field @for="name" @label="Name" />
          <f.Submit />
        </Form>
      </template>,
    )

    await ui.submit()
    assert.deepEqual(ui.name.errors, ['Ada is too short'])
    await ui.name.fillIn('Pending')
    holder.user = grace
    await settled()
    assert.strictEqual(ui.name.value, '', 'the field shows the new model')
    assert.deepEqual(ui.name.errors, [])
    await testElement('fw-commit').should.be.absent()
    assert.strictEqual(ui.status, 'clean')
    assert.strictEqual(grace.name, '')
    assert.strictEqual(ada.name, 'Ada')

    await ui.name.fillIn('Hopper')
    await ui.name.commit()
    assert.strictEqual(grace.name, 'Hopper')
  })

  test('a validation that ends after a swap of @model shows no errors', async function (assert) {
    const holder = new Holder(new User('Ada'))
    let finish: ((errors: ErrorMap) => void) | undefined
    const validator = () => new Promise<ErrorMap>(resolve => (finish = resolve))

    await render(
      <template>
        <Form @model={{holder.user}} @validator={{validator}} as |f|>
          <f.Field @for="name" @label="Name" />
          <f.Submit />
        </Form>
      </template>,
    )

    const submitted = ui.submit()
    await waitUntil(() => finish)
    holder.user = new User('Grace')
    await rerender()
    finish!({ name: ['Ada is wrong'] })
    await submitted
    assert.deepEqual(ui.name.errors, [])
  })

  test('Enter on the cancel button cancels, and Enter in an input method does not commit', async function (assert) {
    const user = new User('Ada')
    await render(
      <template>
        <Form @model={{user}} @requireConfirm={{true}} as |f|>
          <f.Field @for="name" @label="Name" />
        </Form>
      </template>,
    )

    await ui.name.fillIn('Grace')
    const cancel = ui.name.element.querySelector('[data-test-fw-cancel]')!
    await triggerKeyEvent(cancel, 'keydown', 'Enter')
    assert.strictEqual(user.name, 'Ada', 'the browser clicks the button; the field does not commit')
    await triggerEvent(ui.name.control, 'keydown', { key: 'Enter', isComposing: true })
    assert.strictEqual(user.name, 'Ada', 'Enter chooses a word of the input method')
    await triggerEvent(ui.name.control, 'keydown', { key: 'Escape', isComposing: true })
    assert.strictEqual(ui.name.value, 'Grace', 'Escape closes the input method')
    await triggerKeyEvent(ui.name.control, 'keydown', 'Enter')
    assert.strictEqual(user.name, 'Grace')
  })

  test('a function validator can give its paths in brackets', async function (assert) {
    const user = new User('Ada')
    const errors: ErrorMap = { ' name ': ['One'], name: ['Two'], 'tags[0]': ['Three'] }
    assert.deepEqual(await runValidator<any>(() => errors, user), {
      name: ['One', 'Two'],
      'tags.0': ['Three'],
    })
  })

  test('a path can have the name of a member of Object', async function (assert) {
    const model = { constructor: 'Ferrari', valueOf: 'x' } as unknown as Record<string, unknown>
    const validator = {
      '~standard': {
        version: 1 as const,
        vendor: 'test',
        validate: () => ({ issues: [{ message: 'No', path: ['constructor'] }] }),
      },
    }
    const car = new FormHarness()
    await render(
      <template>
        <Form @model={{model}} @validator={{validator}} as |f|>
          <f.Field @for="constructor" @label="Constructor" />
          <f.Field @for="valueOf" @label="Value of" />
          <f.Submit />
        </Form>
      </template>,
    )
    assert.dom('[data-test-fw-error]').doesNotExist()
    await car.submit()
    assert.dom('[data-test-fw-field="constructor"] [data-test-fw-error]').hasText('No')
    assert.dom('[data-test-fw-error]').exists({ count: 1 })
  })

  test('a submit saves each level of nested forms in turn, and only the forms with changes', async function (assert) {
    const saved: string[] = []
    const part = (name: string, city: string) => ({ city, save: () => void saved.push(name) })
    const root = part('root', '')
    const clean = part('clean', 'Paris')
    const changed = part('changed', 'Paris')
    const inner = part('inner', 'Paris')
    await render(
      <template>
        <Form @model={{root}} as |f|>
          <f.Form @model={{clean}} @name="clean" as |c|>
            <c.Field @for="city" @label="City" />
          </f.Form>
          <f.Form @model={{changed}} @name="address" as |c|>
            <c.Form @model={{inner}} @name="inner" as |i|>
              <i.Field @for="city" @label="City" />
            </c.Form>
            <c.Field @for="city" @label="City" />
          </f.Form>
          <f.Submit />
        </Form>
      </template>,
    )
    await fillIn('[data-test-fw-form="address"] > [data-test-fw-field="city"] input', 'Rome')
    await fillIn('[data-test-fw-form="inner"] input', 'Oslo')
    await ui.submit()
    assert.deepEqual(saved, ['root', 'changed', 'inner'])
  })

  test('the fieldset of a group has its description, and the control has none', async function (assert) {
    registerControl('review-fixes-group', Describes, { group: true })
    registerControl('review-fixes-single', Describes)
    const model = { group: '', single: '' }
    await render(
      <template>
        <Form @model={{model}} as |f|>
          <f.Field @for="group" @control="review-fixes-group" @label="Group" @hint="A hint" />
          <f.Field @for="single" @control="review-fixes-single" @label="Single" @hint="A hint" />
        </Form>
      </template>,
    )
    assert.dom('[data-test-fw-field="group"] output').hasText('')
    assert.dom('[data-test-fw-field="single"] output').hasText(/-hint$/)
  })
})
