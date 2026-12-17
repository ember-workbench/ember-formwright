import { module, test } from 'qunit'
import { setupTest } from 'test-app/tests/helpers'
import { hasControl, registerControl, lookupControl } from '@ember-formwright/ember'
import { fieldsOf, logicOf, pickControl, type FieldDescriptor } from '@ember-formwright/json-schema'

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
      properties: { sku: { type: 'string' }, quantity: { type: 'integer', minimum: 1 } },
    },
  },
}

const byKey = (fields: FieldDescriptor[], key: string) => fields.find(f => f.key === key)!

module('Integration | schema fields', function (hooks) {
  setupTest(hooks)

  test('hasControl tells if a control name is registered, and never throws', function (assert) {
    assert.true(hasControl('select'))
    assert.false(hasControl('schema-fields-test-unknown'))
    registerControl('schema-fields-test-known', lookupControl('checkbox'))
    assert.true(hasControl('schema-fields-test-known'))
  })

  test('pickControl takes the first registered name', function (assert) {
    assert.strictEqual(pickControl(['schema-fields-test-missing', 'checkbox']), 'checkbox')
    registerControl('schema-fields-test-toggle', lookupControl('checkbox'))
    assert.strictEqual(
      pickControl(['schema-fields-test-toggle', 'checkbox']),
      'schema-fields-test-toggle',
    )
    assert.strictEqual(pickControl(['schema-fields-test-none']), 'input', 'no match gives input')
  })

  test('fieldsOf gives one descriptor for each property, in schema order', function (assert) {
    const fields = fieldsOf(signup)
    assert.deepEqual(
      fields.map(f => f.key),
      ['name', 'email', 'plan', 'active', 'startsOn', 'notes', 'address', 'lines'],
    )
    assert.deepEqual(
      fields.filter(f => f.required).map(f => f.key),
      ['name', 'email', 'plan'],
    )
    assert.strictEqual(byKey(fields, 'startsOn').label, 'Start date', 'the x-formwright label')
    assert.strictEqual(byKey(fields, 'notes').label, 'Notes', 'the property name in sentence case')
  })

  test('each type gets its ordered control names', function (assert) {
    const fields = fieldsOf(signup)
    assert.deepEqual(byKey(fields, 'name').controls, ['input'])
    assert.deepEqual(byKey(fields, 'email').controls, ['email', 'input'])
    assert.deepEqual(byKey(fields, 'plan').controls, ['radio', 'select'])
    assert.deepEqual(byKey(fields, 'active').controls, ['switch', 'checkbox'])
    assert.deepEqual(byKey(fields, 'startsOn').controls, ['date-picker', 'date'])
    assert.deepEqual(byKey(fields, 'notes').controls, ['textarea'])
  })

  test('an enum gives options, and its size picks the control', function (assert) {
    const many = (n: number) => Array.from({ length: n }, (_, i) => `option-${i}`)
    const fields = fieldsOf({
      type: 'object',
      properties: {
        size: { enum: many(8) },
        country: { enum: many(20) },
        tier: {
          oneOf: [
            { const: 'free', title: 'Free plan' },
            { const: 'paid', title: 'Paid plan' },
          ],
        },
        tags: { type: 'array', items: { enum: ['red', 'green'] }, uniqueItems: true },
      },
    })
    assert.deepEqual(byKey(fields, 'size').controls, ['select', 'native-select'])
    assert.deepEqual(byKey(fields, 'country').controls, ['combobox', 'select'])
    assert.deepEqual(byKey(fields, 'tier').controls, ['radio', 'select'])
    assert.deepEqual(byKey(fields, 'tier').options, [
      { value: 'free', label: 'Free plan' },
      { value: 'paid', label: 'Paid plan' },
    ])
    assert.deepEqual(byKey(fields, 'tags').controls, ['checkbox-group', 'toggle-group'])
    assert.deepEqual(byKey(fields, 'tags').options?.[0], { value: 'red', label: 'Red' })
  })

  test('labels keep acronyms in capitals', function (assert) {
    const fields = fieldsOf({
      type: 'object',
      properties: { country: { enum: ['US', 'CA'] }, billingIBAN: { type: 'string' } },
    })
    assert.deepEqual(
      byKey(fields, 'country').options?.map(o => o.label),
      ['US', 'CA'],
    )
    assert.strictEqual(byKey(fields, 'billingIBAN').label, 'Billing IBAN')
  })

  test('numbers: a short range gives a slider, else a number input', function (assert) {
    const fields = fieldsOf({
      type: 'object',
      properties: {
        rating: { type: 'integer', minimum: 1, maximum: 5 },
        age: { type: 'integer', minimum: 0 },
        price: { type: ['number', 'null'] },
      },
    })
    assert.deepEqual(byKey(fields, 'rating').controls, ['slider', 'number'])
    assert.deepEqual(byKey(fields, 'age').controls, ['number', 'input'])
    assert.deepEqual(
      byKey(fields, 'price').controls,
      ['number', 'input'],
      'null is not a type of field',
    )
  })

  test('objects and arrays of objects get child descriptors', function (assert) {
    const fields = fieldsOf(signup)
    const address = byKey(fields, 'address')
    assert.strictEqual(address.kind, 'object')
    assert.deepEqual(
      address.fields!.map(f => [f.key, f.path]),
      [
        ['street', 'address.street'],
        ['city', 'address.city'],
      ],
    )
    const lines = byKey(fields, 'lines')
    assert.strictEqual(lines.kind, 'list')
    assert.deepEqual(
      lines.fields!.map(f => [f.key, f.required]),
      [
        ['sku', true],
        ['quantity', false],
      ],
    )
  })

  test('x-formwright and @hints set order, hidden, hint and placeholder', function (assert) {
    const schema = {
      type: 'object',
      properties: {
        name: { type: 'string' },
        email: { type: 'string', 'x-formwright': { order: 1, placeholder: 'you@example.com' } },
        secret: { type: 'string', 'x-formwright': { hidden: true } },
        notes: { type: 'string' },
      },
    }
    const fields = fieldsOf(schema, {
      hints: { notes: { hint: 'Shown to the team', control: 'textarea' } },
    })
    assert.deepEqual(
      fields.map(f => f.key),
      ['email', 'name', 'notes'],
    )
    assert.strictEqual(byKey(fields, 'email').placeholder, 'you@example.com')
    assert.strictEqual(byKey(fields, 'notes').hint, 'Shown to the team')
    assert.deepEqual(byKey(fields, 'notes').controls, ['textarea'], 'a hint control wins')
  })

  test('allOf merges, and draft-07 definitions resolve', function (assert) {
    const fields = fieldsOf({
      $schema: 'http://json-schema.org/draft-07/schema#',
      definitions: {
        Named: { type: 'object', required: ['name'], properties: { name: { type: 'string' } } },
      },
      allOf: [
        { $ref: '#/definitions/Named' },
        { type: 'object', properties: { age: { type: 'integer' } } },
      ],
    })
    assert.deepEqual(
      fields.map(f => [f.key, f.required]),
      [
        ['name', true],
        ['age', false],
      ],
    )
  })

  test('allOf keeps the conditions of each part, and merges the dependents', function (assert) {
    const schema = {
      type: 'object',
      properties: { a: { type: 'string' } },
      allOf: [
        {
          if: { properties: { a: { const: 'x' } } },
          then: { properties: { b: { type: 'string' } } },
        },
        {
          allOf: [{ if: { properties: { a: { const: 'y' } } }, else: { required: ['a'] } }],
          dependentRequired: { a: ['c'] },
        },
      ],
      if: { properties: { a: { const: 'z' } } },
      then: { required: ['a'] },
    }
    const { conditions, dependents } = logicOf(schema)
    assert.deepEqual(
      conditions.map(c => [c.then.fields.map(f => f.key), c.then.required, c.else.required]),
      [
        [['b'], [], []],
        [[], [], ['a']],
        [[], ['a'], []],
      ],
    )
    assert.deepEqual(dependents, [{ key: 'a', part: { required: ['c'], fields: [] } }])
  })
})
