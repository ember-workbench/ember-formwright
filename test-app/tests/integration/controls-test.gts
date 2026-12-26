import { module, test } from 'qunit'
import { FieldHarness, FormHarness, InputHarness } from '@ember-formwright/test-support'
import { setupRenderingTest } from 'test-app/tests/helpers'
import { render, blur, fillIn, focus } from '@ember/test-helpers'
import Component from '@glimmer/component'
import type { TOC } from '@ember/component/template-only'
import { on } from '@ember/modifier'
import { get } from '@ember/helper'
import { a11yAudit } from 'ember-a11y-testing/test-support'
import {
  Form,
  registerControl,
  lookupControl,
  type ControlName,
  type ControlSignature,
} from '@ember-formwright/ember'
import { TestForm } from 'test-app/tests/helpers/test-form'

declare module '@ember-formwright/ember' {
  interface FormwrightControls {
    /** Registered by the custom controls test. */
    stepper: ControlSignature<number>
  }
}

const SIZES = [
  { id: 's', label: 'Small' },
  { id: 'm', label: 'Medium' },
  { id: 'l', label: 'Large', disabled: true },
]

/** `05:30` as minutes. */
const toMinutes = (time: string) => Number(time.slice(0, 2)) * 60 + Number(time.slice(3, 5))

module('Integration | controls', function (hooks) {
  setupRenderingTest(hooks)

  let ui: TestForm
  hooks.beforeEach(function () {
    ui = new TestForm()
  })

  test('input types map to native inputs', async function () {
    const model = {}
    const types: [ControlName, string][] = [
      ['email', 'email'],
      ['password', 'password'],
      ['search', 'search'],
      ['tel', 'tel'],
      ['url', 'url'],
      ['color', 'color'],
      ['date', 'date'],
      ['datetime', 'datetime-local'],
      ['time', 'time'],
      ['range', 'range'],
      ['number', 'number'],
    ]

    await render(
      <template>
        <Form @model={{model}} as |f|>
          {{#each types as |t|}}
            <f.Field @for={{get t 0}} @control={{get t 0}} @label={{get t 0}} />
          {{/each}}
        </Form>
      </template>,
    )

    for (const [control, type] of types) {
      const field = ui.field(control!, FieldHarness)
      await field.controlAttribute('type').should.equal(type!)
      await field.read('type').should.equal(control!)
    }
  })

  test('datetime stores the moment in UTC, and shows it in the time zone of the user', async function (assert) {
    const model = { at: '2026-01-31T14:00:00Z' }
    const min = '2026-01-01T00:00:00Z'

    await render(
      <template>
        <Form @model={{model}} as |f|>
          <f.Field @for="at" @control="datetime" @label="At" @min={{min}} />
        </Form>
      </template>,
    )
    const at = ui.field('at', InputHarness)
    const local = (iso: string) => {
      const date = new Date(iso)
      return new Date(date.getTime() - date.getTimezoneOffset() * 60_000).toISOString().slice(0, 16)
    }

    assert.strictEqual(at.value, local('2026-01-31T14:00:00Z'))
    await at.controlAttribute('min').should.equal(local(min))
    await at.fillIn('2026-07-04T09:30')
    assert.strictEqual(
      model.at,
      new Date('2026-07-04T09:30').toISOString().replace('.000Z', 'Z'),
      'no milliseconds when there are none',
    )
    assert.strictEqual(at.value, '2026-07-04T09:30')
    await at.fillIn('0002-07-04T09:30')
    assert.strictEqual(at.value, '0002-07-04T09:30', 'a year that the user did not complete')
    await at.fillIn('')
    assert.strictEqual(model.at, '')
  })

  test('datetime and time show a value with no zone as it is', async function (assert) {
    const model = { at: '2026-01-31T14:00', time: '09:30' }

    await render(
      <template>
        <Form @model={{model}} as |f|>
          <f.Field @for="at" @control="datetime" @label="At" />
          <f.Field @for="time" @control="time" @label="Time" />
        </Form>
      </template>,
    )

    assert.strictEqual(ui.field('at', InputHarness).value, '2026-01-31T14:00')
    assert.strictEqual(ui.field('time', InputHarness).value, '09:30')
  })

  test('time stores its offset: the one of the value, else the one of the user', async function (assert) {
    const model = { opens: '09:00:00+05:30', closes: '' }

    await render(
      <template>
        <Form @model={{model}} as |f|>
          <f.Field @for="opens" @control="time" @label="Opens" />
          <f.Field @for="closes" @control="time" @label="Closes" />
        </Form>
      </template>,
    )
    const opens = ui.field('opens', InputHarness)

    assert.strictEqual(opens.value, '09:00')
    await opens.fillIn('10:15')
    assert.strictEqual(model.opens, '10:15:00+05:30')
    await opens.fillIn('')
    assert.strictEqual(model.opens, '')
    await opens.fillIn('11:00:20')
    assert.strictEqual(model.opens, '11:00:20+05:30', 'a cleared time keeps its offset')

    const closes = ui.field('closes', InputHarness)
    await closes.fillIn('17:45')
    const [time, offset] = [model.closes.slice(0, 8), model.closes.slice(8)]
    assert.strictEqual(time, '17:45:00')
    const minutes = offset === 'Z' ? 0 : Number(`${offset[0]}1`) * toMinutes(offset.slice(1))
    assert.strictEqual(minutes, 0 - new Date().getTimezoneOffset())
  })

  test('number stores numbers, empty stores null', async function (assert) {
    const model: { qty: number | null } = { qty: 1 }

    await render(
      <template>
        <Form @model={{model}} as |f|>
          <f.Field @for="qty" @control="number" @label="Qty" />
        </Form>
      </template>,
    )

    await ui.qty.fillIn('42')
    assert.strictEqual(model.qty, 42)
    await ui.qty.fillIn('')
    assert.strictEqual(model.qty, null)
  })

  test('select: objects, placeholder, disabled options and unknown values', async function (assert) {
    const model: { size: unknown } = { size: undefined }

    await render(
      <template>
        <Form @model={{model}} as |f|>
          <f.Field
            @for="size"
            @control="select"
            @label="Size"
            @options={{SIZES}}
            @placeholder="Pick a size"
          />
        </Form>
      </template>,
    )

    await ui.size.read('selectedText').should.equal('Pick a size')
    await ui.size.isOptionDisabled('l').should.be.true()

    await ui.size.select('m')
    assert.strictEqual(model.size, SIZES[1], 'stores the option object by default')
    assert.strictEqual(ui.size.value, 'm')
  })

  test('select: @storeKey stores the key, and primitives work', async function (assert) {
    const model: { size: string | null; color: string | null } = { size: 's', color: 'red' }
    const colors = ['red', 'green']

    await render(
      <template>
        <Form @model={{model}} as |f|>
          <f.Field
            @for="size"
            @control="select"
            @label="Size"
            @options={{SIZES}}
            @storeKey={{true}}
          />
          <f.Field @for="color" @control="select" @label="Color" @options={{colors}} />
        </Form>
      </template>,
    )

    assert.strictEqual(ui.size.value, 's', 'selects the stored key on first render')
    await ui.size.select('m')
    assert.strictEqual(model.size, 'm')
    await ui.color.select('green')
    assert.strictEqual(model.color, 'green')
  })

  test('select: a value missing from the options still shows', async function () {
    const model: { color: string | null } = { color: 'blue' }
    const colors = ['red', 'green']

    await render(
      <template>
        <Form @model={{model}} as |f|>
          <f.Field @for="color" @control="select" @label="Color" @options={{colors}} />
        </Form>
      </template>,
    )

    await ui.color.read('selectedText').should.equal('blue')
  })

  test('radio group', async function (assert) {
    const model = { size: 's' }

    await render(
      <template>
        <Form @model={{model}} as |f|>
          <f.Field
            @for="size"
            @control="radio"
            @label="Size"
            @options={{SIZES}}
            @storeKey={{true}}
          />
        </Form>
      </template>,
    )

    await ui.sizeRadio.read('hasLegend').should.be.true()
    await ui.sizeRadio.read('label').should.equal('Size')
    assert.strictEqual(ui.sizeRadio.value, 's')
    await ui.sizeRadio.select('m')
    assert.strictEqual(model.size, 'm')
    await a11yAudit()
    assert.ok(true)
  })

  test('checkbox', async function (assert) {
    const model = { agree: false }

    await render(
      <template>
        <Form @model={{model}} as |f|>
          <f.Field @for="agree" @control="checkbox" @label="I agree" />
        </Form>
      </template>,
    )

    await ui.agree.check()
    assert.true(model.agree)
    assert.true(ui.agree.value)
    await ui.agree.uncheck()
    assert.false(model.agree)
  })

  test('checkbox group with a selection max', async function (assert) {
    const model: { sizes: string[] } = { sizes: [] }

    await render(
      <template>
        <Form @model={{model}} as |f|>
          <f.Field
            @for="sizes"
            @control="checkbox-group"
            @label="Sizes"
            @options={{SIZES}}
            @storeKey={{true}}
            @max={{1}}
          />
        </Form>
      </template>,
    )

    await ui.sizes.select(['s'])
    assert.deepEqual(model.sizes, ['s'])
    await ui.sizes.isOptionDisabled('m').should.be.true() // at max, unchecked options disable
    await ui.sizes.toggle('s')
    assert.deepEqual(model.sizes, [])
    assert.deepEqual(ui.sizes.value, [])
  })

  test('textarea', async function (assert) {
    const model = { bio: 'hi' }

    await render(
      <template>
        <Form @model={{model}} as |f|>
          <f.Field @for="bio" @control="textarea" @label="Bio" />
        </Form>
      </template>,
    )

    assert.strictEqual(ui.bio.value, 'hi')
    await ui.bio.fillIn('hello')
    assert.strictEqual(model.bio, 'hello')
  })

  test('currency parses and formats with Intl', async function (assert) {
    const model: { price: number | null } = { price: 1234.5 }

    await render(
      <template>
        <Form @model={{model}} as |f|>
          <f.Field @for="price" @control="currency" @label="Price" as |field|>
            <field.Control @currency="EUR" @locale="de-DE" />
          </f.Field>
        </Form>
      </template>,
    )

    // Intl puts a no-break space before the symbol; the harness reads it as a space.
    await ui.price.read('value').should.equal('1.234,50 €')
    await ui.price.fillIn('99,9')
    assert.strictEqual(model.price, 99.9)
    await blur(ui.price.control)
    await ui.price.read('value').should.equal('99,90 €')
    await ui.price.fillIn('')
    assert.strictEqual(model.price, null)
  })

  test('custom controls: pass a component, or register one by name', async function (assert) {
    class Stepper extends Component<ControlSignature<number>> {
      inc = () => this.args.onChange((this.args.value ?? 0) + 1)
      <template>
        <button
          id={{@id}}
          type="button"
          data-test-stepper
          {{on "click" this.inc}}
        >{{@value}}</button>
      </template>
    }
    registerControl('stepper', Stepper)
    const model = { a: 1, b: 5 }

    await render(
      <template>
        <Form @model={{model}} as |f|>
          <f.Field @for="a" @control={{Stepper}} @label="A" />
          <f.Field @for="b" @control="stepper" @label="B" />
        </Form>
      </template>,
    )

    await ui.field('a', FieldHarness).clickControl()
    await ui.field('b', FieldHarness).clickControl()
    assert.deepEqual(model, { a: 2, b: 6 })
  })

  test('inline and confirm modes focus a control whose focusable element is not an input', async function () {
    // A listbox-like control: the field's id is on a div with a tabindex, and a native
    // input that is not the control comes first.
    const Picker: TOC<ControlSignature<string>> = <template>
      <input type="hidden" value={{@value}} />
      <div id={{@id}} role="combobox" aria-expanded="false" tabindex="0" data-test-picker>
        {{@value}}
      </div>
    </template>
    const model = { a: 'x', b: 'y' }

    await render(
      <template>
        <Form @model={{model}} @inline={{true}} as |f|>
          <f.Field @for="a" @control={{Picker}} @label="A" />
        </Form>
        <Form @model={{model}} @inline={{true}} @callout={{true}} @name="callout" as |f|>
          <f.Field @for="b" @control={{Picker}} @label="B" />
        </Form>
      </template>,
    )

    const a = ui.field('a', FieldHarness)
    const b = new FormHarness('callout').field('b', FieldHarness)
    await a.edit()
    await a.read('isFocused').should.be.true()
    await a.controlAttribute('data-test-picker').should.not.be.null()
    await b.edit()
    await b.read('isFocused').should.be.true()
    await b.controlAttribute('data-test-picker').should.not.be.null()
  })

  test('a control is told when it renders inside a callout', async function () {
    const Where: TOC<ControlSignature<string>> = <template>
      <input id={{@id}} data-test-where={{if @callout "callout" "inline"}} />
    </template>
    const model = { a: '', b: '' }

    await render(
      <template>
        <Form @model={{model}} @inline={{true}} as |f|>
          <f.Field @for="a" @control={{Where}} @label="A" />
        </Form>
        <Form @model={{model}} @inline={{true}} @callout={{true}} @name="callout" as |f|>
          <f.Field @for="b" @control={{Where}} @label="B" />
        </Form>
      </template>,
    )

    const a = ui.field('a', FieldHarness)
    const b = new FormHarness('callout').field('b', FieldHarness)
    await a.edit()
    await b.edit()
    await a.controlAttribute('data-test-where').should.equal('inline')
    await b.controlAttribute('data-test-where').should.equal('callout')
  })

  test('an unknown control name throws a helpful error', function (assert) {
    assert.throws(() => lookupControl('nope'), /Unknown Formwright control "nope"/)
  })

  test('currency reads the digits and the minus sign of the locale', async function (assert) {
    const model: { price: number | null } = { price: -5 }
    const state = new (class {
      locale = 'sv-SE'
    })()

    for (const locale of ['sv-SE', 'ar-EG', 'fa-IR', 'en-US']) {
      state.locale = locale
      model.price = -5
      await render(
        <template>
          <Form @model={{model}} as |f|>
            <f.Field @for="price" @control="currency" @label="Price" @locale={{state.locale}} />
          </Form>
        </template>,
      )
      const input = ui.price.control as HTMLInputElement
      await focus(input)
      // The user adds a digit to the text that the control shows.
      const two = new Intl.NumberFormat(locale).format(2)
      const separator = new Intl.NumberFormat(locale).format(1.5).charAt(1)
      await fillIn(input, `${input.value}${two}${separator}${two}`)
      assert.strictEqual(model.price, -52.2, locale)
      await fillIn(input, '-7')
      assert.strictEqual(model.price, -7, `${locale}: the digits of the keyboard`)
    }
  })
})
