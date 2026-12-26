import { module, test } from 'qunit'
import { setupRenderingTest } from 'test-app/tests/helpers'
import { render } from '@ember/test-helpers'
import {
  SchemaForm,
  activeFields,
  fieldsOf,
  jsonSchema,
  logicOf,
  matches,
} from '@ember-formwright/json-schema'
import { FieldHarness, SchemaFormHarness, testElement } from '@ember-formwright/test-support'

const address = {
  type: 'object',
  properties: {
    country: { enum: ['US', 'CA'] },
    zip: { type: 'string' },
  },
  if: { properties: { country: { const: 'US' } }, required: ['country'] },
  then: { required: ['zip'] },
  else: { properties: { postcode: { type: 'string', title: 'Postcode' } } },
}

const isRequired = (path: string) => new SchemaFormHarness().field(path, FieldHarness).isRequired

module('Integration | SchemaForm logic', function (hooks) {
  setupRenderingTest(hooks)

  test('if, then and else change the fields and the required marks as values change', async function (assert) {
    const model = { country: 'US', zip: '' }
    await render(<template><SchemaForm @schema={{address}} @model={{model}} /></template>)
    const ui = new SchemaFormHarness()

    assert.true(isRequired('zip'), 'then: zip is required for US')
    await testElement('fw-field', 'postcode').should.be.absent()

    await ui.field('country').select('CA')
    assert.false(isRequired('zip'), 'zip is not required for CA')
    await testElement('fw-field', 'postcode').should.not.be.absent() // else: postcode shows
  })

  test('dependentRequired and dependentSchemas follow the value of a property', async function (assert) {
    const schema = {
      type: 'object',
      properties: {
        creditCard: { type: 'string' },
        billingAddress: { type: 'string' },
        gift: { type: 'boolean' },
      },
      dependentRequired: { creditCard: ['billingAddress'] },
      dependentSchemas: { gift: { properties: { message: { type: 'string' } } } },
    }
    const model = {}
    await render(<template><SchemaForm @schema={{schema}} @model={{model}} /></template>)

    assert.false(isRequired('billingAddress'))
    await testElement('fw-field', 'message').should.be.absent()
    await new SchemaFormHarness().field('creditCard').fillIn('4111')
    assert.true(isRequired('billingAddress'), 'a credit card needs a billing address')
    await new SchemaFormHarness().field('gift').check()
    await testElement('fw-field', 'message').should.not.be.absent() // a gift shows the message field
  })

  test('a oneOf with no discriminator gets a branch picker', async function () {
    const schema = {
      type: 'object',
      properties: {
        payment: {
          title: 'Payment',
          oneOf: [
            {
              title: 'Card',
              type: 'object',
              required: ['number'],
              properties: { number: { type: 'string' }, expiry: { type: 'string' } },
            },
            {
              title: 'Bank transfer',
              type: 'object',
              required: ['iban'],
              properties: { iban: { type: 'string', minLength: 15 } },
            },
          ],
        },
      },
    }
    const model = { payment: { iban: 'DE89370400440532013000' } }
    await render(<template><SchemaForm @schema={{schema}} @model={{model}} /></template>)

    await testElement('fw-branch', 'payment').should.not.be.absent() // a picker for payment
    const form = new SchemaFormHarness()
    // The value matches the second branch, so the picker starts there.
    await form.selectedBranch('payment').should.equal(1)
    await testElement('fw-field', 'iban').should.not.be.absent()
    await testElement('fw-field', 'number').should.be.absent()

    await form.selectBranch('payment', 0)
    await testElement('fw-field', 'number').should.not.be.absent() // the card fields show
    await testElement('fw-field', 'iban').should.be.absent()
  })

  test('a model with no value for an object or a choice gets one, with no render error', async function (assert) {
    const schema = {
      type: 'object',
      properties: {
        name: { type: 'string' },
        payment: {
          oneOf: [
            { title: 'Card', type: 'object', properties: { number: { type: 'string' } } },
            { title: 'Bank transfer', type: 'object', properties: { iban: { type: 'string' } } },
          ],
        },
        address: { type: 'object', properties: { city: { type: 'string' } } },
      },
    }
    const model: Record<string, unknown> = { name: 'Ada' }
    await render(<template><SchemaForm @schema={{schema}} @model={{model}} /></template>)

    assert.deepEqual(model['payment'], {})
    assert.deepEqual(model['address'], {})
    await testElement('fw-field', 'number').should.not.be.absent() // the first branch renders
    await testElement('fw-field', 'city').should.not.be.absent()
  })

  test('a oneOf with a const discriminator picks its branch from the value', async function () {
    const schema = {
      type: 'object',
      properties: {
        payment: {
          oneOf: [
            {
              title: 'Card',
              type: 'object',
              properties: { kind: { const: 'card' }, number: { type: 'string' } },
            },
            {
              title: 'Bank transfer',
              type: 'object',
              properties: { kind: { const: 'bank' }, iban: { type: 'string' } },
            },
          ],
        },
      },
    }
    const model = { payment: { kind: 'card' } }
    await render(<template><SchemaForm @schema={{schema}} @model={{model}} /></template>)
    const ui = new SchemaFormHarness()

    await testElement('fw-branch').should.be.absent() // no picker: the kind field picks the branch
    await testElement('fw-field', 'number').should.not.be.absent()
    await ui.field('payment.kind').select('bank')
    await testElement('fw-field', 'iban').should.not.be.absent()
    await testElement('fw-field', 'number').should.be.absent()
  })

  test('a value with a cleared field keeps its branch', async function () {
    const schema = {
      type: 'object',
      properties: {
        payment: {
          oneOf: [
            { type: 'object', required: ['card'], properties: { card: { type: 'string' } } },
            {
              type: 'object',
              required: ['iban'],
              properties: { iban: { type: 'string' }, day: { type: 'integer' } },
            },
          ],
        },
      },
    }
    const model = { payment: { iban: 'DE89', day: null } }
    await render(<template><SchemaForm @schema={{schema}} @model={{model}} /></template>)

    await new SchemaFormHarness().selectedBranch('payment').should.equal(1)
    await testElement('fw-field', 'iban').should.not.be.absent()
  })

  test('a condition reads a cleared field as the validator does: as no value', async function (assert) {
    const schema = {
      type: 'object',
      $defs: { Country: { enum: ['US', 'CA'] } },
      properties: {
        country: { anyOf: [{ $ref: '#/$defs/Country' }] },
        until: { type: ['string', 'null'] },
      },
      allOf: [
        {
          if: { properties: { country: { const: 'US' } } },
          then: { properties: { state: { type: 'string' } }, required: ['state'] },
        },
        {
          if: { properties: { until: { type: 'null' } }, required: ['until'] },
          then: { properties: { reason: { type: 'string' } } },
        },
      ],
    }
    const keys = (value: object) =>
      activeFields(fieldsOf(schema), logicOf(schema), value, value).map(f => f.key)
    assert.deepEqual(keys({ country: 'CA' }), ['country', 'until'])
    assert.deepEqual(keys({}), ['country', 'until', 'state'])
    assert.deepEqual(keys({ country: null }), ['country', 'until', 'state'])
    assert.deepEqual(keys({ country: 'CA', until: null }), ['country', 'until', 'reason'])
    const { issues } = await jsonSchema(schema)['~standard'].validate({ country: null })
    assert.deepEqual(issues?.at(-1)?.path, ['state'])
  })

  test('x-formwright.rule hides, shows, enables and disables a field', async function (assert) {
    const schema = {
      type: 'object',
      properties: {
        plan: { enum: ['starter', 'team'] },
        seats: {
          type: 'integer',
          'x-formwright': {
            rule: { effect: 'hide', when: { path: 'plan', schema: { const: 'starter' } } },
          },
        },
        notes: {
          type: 'string',
          'x-formwright': {
            rule: { effect: 'disable', when: { path: 'plan', schema: { const: 'starter' } } },
          },
        },
      },
    }
    const model = { plan: 'starter' }
    await render(<template><SchemaForm @schema={{schema}} @model={{model}} /></template>)
    const ui = new SchemaFormHarness()

    await testElement('fw-field', 'seats').should.be.absent()
    assert
      .dom('[data-test-fw-field="notes"] textarea, [data-test-fw-field="notes"] input')
      .isDisabled()
    await ui.field('plan').select('team')
    await testElement('fw-field', 'seats').should.not.be.absent()
    assert
      .dom('[data-test-fw-field="notes"] textarea, [data-test-fw-field="notes"] input')
      .isNotDisabled()
  })

  test('the logic of 100 fields and 20 conditions runs in 16 ms or less', function (assert) {
    const properties: Record<string, object> = {}
    const allOf: object[] = []
    for (let i = 0; i < 100; i++) properties[`f${i}`] = { type: 'string' }
    for (let i = 0; i < 20; i++) {
      allOf.push({
        if: { properties: { [`f${i}`]: { const: 'x' } } },
        then: { required: [`f${i + 50}`] },
      })
    }
    const schema = { type: 'object', properties, allOf }
    const fields = fieldsOf(schema)
    const logic = logicOf(schema)
    const value = Object.fromEntries(Object.keys(properties).map((k, i) => [k, i % 2 ? 'x' : 'y']))
    activeFields(fields, logic, value, value)
    const start = performance.now()
    for (let run = 0; run < 10; run++) activeFields(fields, logic, value, value)
    const each = (performance.now() - start) / 10
    assert.true(each <= 16, `${each.toFixed(2)} ms for each run`)
  })

  test('a condition on a value of a nested object follows that value', async function (assert) {
    const schema = {
      type: 'object',
      properties: {
        address: { type: 'object', properties: { country: { type: 'string' } } },
        taxId: { type: 'string' },
      },
      if: {
        properties: {
          address: { properties: { country: { const: 'US' } }, required: ['country'] },
        },
      },
      then: { required: ['taxId'] },
    }
    const model = { address: {} }
    await render(<template><SchemaForm @schema={{schema}} @model={{model}} /></template>)

    assert.false(isRequired('taxId'))
    await new SchemaFormHarness().field('address.country').fillIn('US')
    assert.true(isRequired('taxId'))
  })

  test('objects and lists of a branch, of the logic and of a list item have a value to edit', async function (assert) {
    const size = { type: 'object', properties: { width: { type: 'integer', default: 1 } } }
    const lines = { type: 'array', items: { type: 'object', properties: { size } } }
    const schema = {
      type: 'object',
      properties: {
        kind: { type: 'string' },
        lines,
        payment: {
          oneOf: [
            { type: 'object', properties: { card: { type: 'object', properties: { no: {} } } } },
            { type: 'object', properties: { bank: { type: 'object', properties: { iban: {} } } } },
          ],
        },
      },
      if: { properties: { kind: { const: 'box' } }, required: ['kind'] },
      then: { properties: { box: size, more: lines } },
    }
    const model: Record<string, any> = { lines: [{}] }
    await render(<template><SchemaForm @schema={{schema}} @model={{model}} /></template>)
    const ui = new SchemaFormHarness()

    await ui.field('lines.0.size.width').fillIn('4')
    assert.strictEqual(model['lines'][0].size.width, 4, 'an item that the model had')
    await ui.field('payment.card.no').fillIn('4111')
    assert.strictEqual(model['payment'].card.no, '4111', 'the first branch')
    await ui.selectBranch('payment', 1)
    await ui.field('payment.bank.iban').fillIn('DE89')
    assert.strictEqual(model['payment'].bank.iban, 'DE89', 'a branch that the user picks')
    await ui.field('kind').fillIn('box')
    await ui.field('box.width').fillIn('7')
    assert.strictEqual(model['box'].width, 7, 'an object that the logic adds')
    await ui.list('more').add()
    assert.deepEqual(model['more'], [{ size: { width: 1 } }], 'a list that the logic adds')
  })

  test('a condition on a nested value with a $ref follows that value', async function (assert) {
    const schema = {
      type: 'object',
      $defs: { American: { properties: { country: { const: 'US' } }, required: ['country'] } },
      properties: {
        address: { type: 'object', properties: { country: { enum: ['US', 'CA'] } } },
        taxId: { type: 'string' },
      },
      if: { properties: { address: { $ref: '#/$defs/American' } } },
      then: { required: ['taxId'] },
    }
    const model = { address: { country: 'CA' } }
    await render(<template><SchemaForm @schema={{schema}} @model={{model}} /></template>)

    assert.false(isRequired('taxId'))
    await new SchemaFormHarness().field('address.country').select('US')
    assert.true(isRequired('taxId'))
  })

  test('a schema with an $id and definitions validates after the conditions run', async function (assert) {
    const schema = {
      $id: 'https://example.com/order.json',
      $defs: {
        Zip: { type: 'string', minLength: 5 },
        Address: { type: 'object', properties: { zip: { $ref: '#/$defs/Zip' } } },
      },
      type: 'object',
      properties: { country: { type: 'string' }, address: { $ref: '#/$defs/Address' } },
      if: { properties: { country: { const: 'US' } } },
      then: { properties: { state: { type: 'string' } } },
    }
    const value = { country: 'US', address: { zip: '1' } }
    const fields = activeFields(fieldsOf(schema), logicOf(schema), value, value)
    assert.deepEqual(
      fields.map(f => f.key),
      ['country', 'address', 'state'],
    )
    const result = await jsonSchema(schema)['~standard'].validate(value)
    assert.deepEqual(result.issues?.at(-1)?.path, ['address', 'zip'])
  })

  test('a rule keeps its own definitions', function (assert) {
    const schema = {
      type: 'object',
      $defs: { Other: { type: 'string' } },
      properties: { country: { type: 'string' }, state: { type: 'string' } },
    }
    const when = {
      path: 'country',
      schema: { $defs: { US: { const: 'US' } }, allOf: [{ $ref: '#/$defs/US' }] },
    }
    const hints = { state: { rule: { effect: 'show' as const, when } } }
    const keys = (value: object) =>
      activeFields(fieldsOf(schema, { hints }), undefined, value, value).map(f => f.key)
    assert.deepEqual(keys({ country: 'US' }), ['country', 'state'])
    assert.deepEqual(keys({ country: 'CA' }), ['country'])
  })

  test('a value picks its branch when a property next to the oneOf is missing', function (assert) {
    const branch = (key: string) => ({
      $id: `https://example.com/${key}.json`,
      type: 'object',
      properties: { [key]: { type: 'string' } },
      required: [key],
    })
    const schema = {
      type: 'object',
      $defs: { Card: branch('card'), Bank: branch('iban') },
      properties: {
        payment: {
          type: 'object',
          properties: { amount: { type: 'number' } },
          required: ['amount'],
          oneOf: [{ $ref: '#/$defs/Card' }, { $ref: '#/$defs/Bank' }],
        },
      },
    }
    const [payment] = fieldsOf(schema)
    assert.deepEqual(
      payment!.branches!.map(b => matches(b.schema, { iban: 'DE1' })),
      [false, true],
    )
  })
})
