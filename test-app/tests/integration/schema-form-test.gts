import { module, test } from 'qunit'
import { setupRenderingTest } from 'test-app/tests/helpers'
import { render, settled } from '@ember/test-helpers'
import { tracked } from '@glimmer/tracking'
import { a11yAudit } from 'ember-a11y-testing/test-support'
import { Form, type ControlSignature } from '@ember-formwright/ember'
import { SchemaFields, SchemaForm } from '@ember-formwright/json-schema'
import { SchemaFormHarness, testElement } from '@ember-formwright/test-support'
import type { TOC } from '@ember/component/template-only'

const signup = {
  $schema: 'https://json-schema.org/draft/2020-12/schema',
  type: 'object',
  required: ['name', 'email', 'plan'],
  properties: {
    name: { type: 'string', minLength: 2 },
    email: { type: 'string', format: 'email' },
    plan: { enum: ['starter', 'team', 'enterprise'] },
    active: { type: 'boolean', default: true },
    startsOn: { type: 'string', format: 'date', 'x-formwright': { label: 'Start date' } },
    notes: { type: 'string', maxLength: 500 },
    address: { $ref: '#/$defs/Address' },
    lines: { type: 'array', items: { $ref: '#/$defs/Line' } },
  },
  $defs: {
    Address: {
      type: 'object',
      properties: { street: { type: 'string' }, city: { type: 'string' } },
    },
    Line: {
      type: 'object',
      required: ['sku'],
      properties: {
        sku: { type: 'string', minLength: 3 },
        quantity: { type: 'integer', minimum: 1 },
      },
    },
  },
}

class SchemaState {
  @tracked schema: object = { type: 'object', properties: { name: { type: 'string' } } }
}

const MapPicker: TOC<ControlSignature<unknown>> = <template>
  <div data-test-map-picker>A map picker</div>
</template>

module('Integration | SchemaForm', function (hooks) {
  setupRenderingTest(hooks)

  test('it renders a field for each property, with the control of its type', async function (assert) {
    const model = { name: 'Ada', email: 'ada@example.com', plan: 'team', lines: [] }

    await render(<template><SchemaForm @schema={{signup}} @model={{model}} /></template>)

    const ui = new SchemaFormHarness()
    assert.strictEqual(ui.field('name').label, 'Name')
    assert.strictEqual(ui.field('startsOn').label, 'Start date')
    assert.strictEqual(ui.field('plan').type, 'radio', 'an enum of 3 gives a radio group')
    assert.strictEqual(ui.field('active').type, 'checkbox', 'core has no switch, so checkbox wins')
    assert.strictEqual(
      ui.field('startsOn').type,
      'date-picker',
      'the test app registers date-picker (power-calendar), so it wins over date',
    )
    assert.strictEqual(ui.field('notes').type, 'textarea')
    await ui.form('address').read('legend').should.equal('Address')
    assert.strictEqual(ui.field('address.city').label, 'City')
    await testElement('fw-list', 'lines').should.not.be.absent()
    await ui.field('name').read('isRequired').should.be.true() // name is required
    await ui.field('notes').read('isRequired').should.be.false()
    await a11yAudit()
  })

  test('the schema validates on submit, and a valid form saves', async function (assert) {
    const model = { name: 'A', email: 'ada@', plan: 'team', lines: [] }
    let saved: unknown
    const save = (value: unknown) => {
      saved = value
    }

    await render(
      <template><SchemaForm @schema={{signup}} @model={{model}} @onSubmit={{save}} /></template>,
    )

    const ui = new SchemaFormHarness()
    await ui.submit()
    assert.strictEqual(saved, undefined)
    assert.deepEqual(ui.errorsAt('name'), ['Enter 2 characters or more'])
    assert.deepEqual(ui.errorsAt('email'), ['Enter a valid email address'])

    await ui.field('name').fillIn('Ada')
    await ui.field('email').fillIn('ada@example.com')
    await ui.submit()
    assert.strictEqual(saved, model)
  })

  test('with no @model, it makes one from the schema defaults', async function (assert) {
    let saved: Record<string, unknown> | undefined
    const save = (value: Record<string, unknown>) => {
      saved = value
    }

    await render(<template><SchemaForm @schema={{signup}} @onSubmit={{save}} /></template>)

    const ui = new SchemaFormHarness()
    assert.true(ui.field('active').value, 'the default of active is true')
    await ui.field('name').fillIn('Ada')
    await ui.field('email').fillIn('ada@example.com')
    await ui.field('plan').select('team')
    await ui.submit()
    assert.strictEqual(saved?.['plan'], 'team', 'the enum value is stored, not the option')
    assert.true(saved?.['active'])
    assert.deepEqual(saved?.['lines'], [])
  })

  test('a list of objects edits its items, and item errors show on their fields', async function (assert) {
    const model = {
      name: 'Ada',
      email: 'ada@example.com',
      plan: 'team',
      lines: [{ sku: 'AB', quantity: 1 }],
    }

    await render(<template><SchemaForm @schema={{signup}} @model={{model}} /></template>)

    const ui = new SchemaFormHarness()
    await ui.submit()
    assert.deepEqual(ui.errorsAt('lines.0.sku'), ['Enter 3 characters or more'])
    await ui.list('lines').add()
    assert.strictEqual(model.lines.length, 2)
  })

  test('a block field replaces the field at its path, and a wrong path warns', async function (assert) {
    const model = { name: 'Ada', email: 'ada@example.com', plan: 'team', lines: [] }
    const warnings: string[] = []
    const warn = console.warn
    console.warn = (message: string) => warnings.push(message)

    await render(
      <template>
        <SchemaForm @schema={{signup}} @model={{model}} as |s|>
          <s.Field @for="address" @label="Address" @control={{MapPicker}} />
          <s.Field @for="adress" @label="Typo" />
        </SchemaForm>
      </template>,
    )

    await testElement('map-picker').should.not.be.absent()
    await testElement('fw-form', 'address').should.be.absent() // the generated fieldset is gone
    await testElement('fw-field', 'address').should.not.be.absent()
    console.warn = warn
    assert.true(
      warnings.some(w => w.includes("no property 'adress'")),
      'a path that the schema does not have warns',
    )
  })

  test('@hints hide a field and change its label', async function (assert) {
    const model = { name: 'Ada', email: 'ada@example.com', plan: 'team', lines: [] }
    const hints = { notes: { hidden: true }, email: { label: 'Work email' } }

    await render(
      <template><SchemaForm @schema={{signup}} @model={{model}} @hints={{hints}} /></template>,
    )

    const ui = new SchemaFormHarness()
    await testElement('fw-field', 'notes').should.be.absent()
    assert.strictEqual(ui.field('email').label, 'Work email')
  })

  test('SchemaFields renders the fields inside a form that the app owns', async function (assert) {
    const model = { name: '', email: '', plan: 'team', lines: [] }

    await render(
      <template>
        <Form @model={{model}} @name="app" as |f|>
          <SchemaFields @form={{f}} @schema={{signup}} />
          <f.Submit>Save</f.Submit>
        </Form>
      </template>,
    )

    const ui = new SchemaFormHarness('app')
    assert.strictEqual(ui.field('email').label, 'Email')
    await ui.part('submit').should.readAs('Save')
  })

  test('a new item gets the defaults of its fields, at each level', async function (assert) {
    const schema = {
      type: 'object',
      properties: {
        lines: {
          type: 'array',
          items: {
            type: 'object',
            properties: {
              sku: { type: 'string', default: 'A1' },
              note: { type: 'string' },
              tags: { type: 'array', items: { type: 'string' }, default: ['new'] },
              size: { type: 'object', properties: { width: { type: 'integer', default: 1 } } },
              parts: { type: 'array', items: { type: 'object', properties: { id: {} } } },
            },
          },
        },
      },
    }
    const model: { lines: Record<string, unknown>[] } = { lines: [] }
    await render(<template><SchemaForm @schema={{schema}} @model={{model}} /></template>)
    await new SchemaFormHarness().list('lines').add()

    assert.deepEqual(model.lines, [{ sku: 'A1', tags: ['new'], size: { width: 1 }, parts: [] }])
    assert.notStrictEqual(
      model.lines[0]!['tags'],
      schema.properties.lines.items.properties.tags.default,
      'the item has its own copy',
    )
  })

  test('a form with cleared optional fields, a date-time and a time saves', async function (assert) {
    const schema = {
      type: 'object',
      properties: {
        age: { type: 'integer' },
        email: { type: 'string', format: 'email' },
        callAt: { type: 'string', format: 'date-time' },
        opensAt: { type: 'string', format: 'time' },
        endsAt: { type: 'string', format: 'date-time' },
      },
    }
    const model = { age: 36, email: 'ada@example.com', endsAt: '2026-01-31T14:00:00Z' }
    let saves = 0
    const save = () => void saves++
    await render(
      <template><SchemaForm @schema={{schema}} @model={{model}} @onSubmit={{save}} /></template>,
    )
    const ui = new SchemaFormHarness()

    assert.strictEqual(ui.field('callAt').type, 'datetime')
    assert.strictEqual(ui.field('opensAt').type, 'time')
    await ui.field('age').fillIn('')
    await ui.field('email').fillIn('')
    await ui.field('endsAt').fillIn('')
    await ui.field('callAt').fillIn('2026-07-04T09:30')
    await ui.field('opensAt').fillIn('08:00')
    await ui.submit()

    for (const path of Object.keys(schema.properties)) assert.deepEqual(ui.errorsAt(path), [], path)
    assert.strictEqual(saves, 1)
  })

  test('a new @schema validates the form', async function (assert) {
    const state = new SchemaState()
    const model = { name: 'Ada' }
    await render(<template><SchemaForm @schema={{state.schema}} @model={{model}} /></template>)
    const ui = new SchemaFormHarness()
    state.schema = { type: 'object', properties: { name: { type: 'string', minLength: 5 } } }
    await settled()
    await ui.submit()
    assert.deepEqual(ui.errorsAt('name'), ['Enter 5 characters or more'])
  })
})
