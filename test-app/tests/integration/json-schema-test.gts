import { module, test } from 'qunit'
import { setupRenderingTest } from 'test-app/tests/helpers'
import { render } from '@ember/test-helpers'
import { setOwner } from '@ember/owner'
import { Form, runValidator } from '@ember-formwright/ember'
import { jsonSchema } from '@ember-formwright/json-schema'
import { registerTranslator, type Message } from '@ember-formwright/test-support'
import { TestForm } from 'test-app/tests/helpers/test-form'

/** The errors of a value, as a loose map: the tests check paths that the value does not have. */
const check = (validator: ReturnType<typeof jsonSchema>, value: object) =>
  runValidator(validator, value) as Promise<Record<string, string[] | undefined>>

const signup = {
  $schema: 'https://json-schema.org/draft/2020-12/schema',
  type: 'object',
  required: ['name', 'email'],
  properties: {
    name: { type: 'string', minLength: 2 },
    email: { type: 'string', format: 'email' },
    tags: { type: 'array', items: { type: 'string' } },
    age: { type: 'integer', minimum: 18 },
  },
} as const

module('Integration | jsonSchema', function (hooks) {
  setupRenderingTest(hooks)

  test('it reports leaf errors only, on the path of each field', async function (assert) {
    const errors = await check(jsonSchema(signup), {
      name: 'A',
      email: 'ada@example.com',
      tags: ['x', 1],
    })
    assert.deepEqual(errors, {
      name: ['Enter 2 characters or more'],
      'tags.1': ['Enter a text value'],
    })
  })

  test('a missing required property gets its error on its own path', async function (assert) {
    const errors = await check(jsonSchema(signup), { name: 'Ada' })
    assert.deepEqual(errors, { email: ['Required'] })
  })

  test('formats and numbers have messages with the schema values', async function (assert) {
    const errors = await check(jsonSchema(signup), {
      name: 'Ada',
      email: 'ada@',
      age: 12,
    })
    assert.deepEqual(errors, {
      email: ['Enter a valid email address'],
      age: ['Enter 18 or more'],
    })
  })

  test('a failed oneOf keeps the errors of the closest branch only', async function (assert) {
    const schema = {
      type: 'object',
      properties: {
        payment: {
          oneOf: [
            {
              type: 'object',
              required: ['number', 'expiry'],
              properties: { number: { type: 'string', minLength: 12 }, expiry: { type: 'string' } },
            },
            {
              type: 'object',
              required: ['iban'],
              properties: { iban: { type: 'string', minLength: 15 } },
            },
          ],
        },
      },
    }
    const errors = await check(jsonSchema(schema), {
      payment: { number: '4111', expiry: '12/29' },
    })
    assert.deepEqual(errors, { 'payment.number': ['Enter 12 characters or more'] })
  })

  test('an optional field that the user clears is valid', async function (assert) {
    const schema = {
      type: 'object',
      required: ['name', 'size'],
      properties: {
        name: { type: 'string', minLength: 2 },
        size: { type: 'integer' },
        age: { type: 'integer', minimum: 18 },
        email: { type: 'string', format: 'email' },
        plan: { enum: ['starter', 'team'] },
        address: { type: 'object', properties: { zip: { type: 'string', minLength: 5 } } },
        lines: {
          type: 'array',
          items: { type: 'object', properties: { count: { type: 'number' } } },
        },
        tags: { type: 'array', items: { type: 'string', minLength: 1 } },
      },
    }
    const cleared = {
      age: null,
      email: '',
      plan: null,
      address: { zip: '' },
      lines: [{ count: null }],
    }
    const value = { name: 'Ada', size: 1, ...cleared }
    assert.deepEqual(await check(jsonSchema(schema), value), {})
    assert.deepEqual(await jsonSchema(schema)['~standard'].validate(value), {
      value: { name: 'Ada', size: 1, address: {}, lines: [{}] },
    })
    assert.strictEqual(value.age, null, 'the model does not change')

    assert.deepEqual(
      await check(jsonSchema(schema), { name: '', size: null, ...cleared, tags: [''] }),
      {
        name: ['Enter 2 characters or more'],
        size: ['Enter a whole number'],
        'tags.0': ['Enter 1 character or more'],
      },
      'a required field and a list item keep their errors',
    )
  })

  test('null stays a value where the schema permits it', async function (assert) {
    const schema = {
      type: 'object',
      properties: { until: { type: ['string', 'null'], format: 'date' }, note: { type: 'string' } },
    }
    const value = { until: null, note: '' }
    const result = await jsonSchema(schema)['~standard'].validate(value)
    assert.deepEqual(result, { value })
  })

  test('a cleared field turns on no dependents, and a condition can make it required', async function (assert) {
    const schema = {
      type: 'object',
      properties: {
        card: { type: 'string' },
        address: { type: 'string' },
        gift: { type: 'boolean' },
        age: { type: 'integer' },
      },
      dependentRequired: { card: ['address'] },
      dependentSchemas: { card: { required: ['address'] } },
      if: { properties: { gift: { const: true } }, required: ['gift'] },
      then: { required: ['age'] },
    }
    assert.deepEqual(await check(jsonSchema(schema), { card: '', age: null }), {})
    assert.deepEqual(await check(jsonSchema(schema), { card: '4111' }), { address: ['Required'] })
    assert.deepEqual(await check(jsonSchema(schema), { gift: true, age: null }), {
      age: ['Enter a whole number'],
    })
  })

  test('dependentRequired puts its error on the dependent property', async function (assert) {
    const schema = {
      type: 'object',
      properties: { creditCard: { type: 'string' }, billingAddress: { type: 'string' } },
      dependentRequired: { creditCard: ['billingAddress'] },
    }
    const errors = await check(jsonSchema(schema), { creditCard: '4111' })
    assert.deepEqual(errors, { billingAddress: ['Required'] })
  })

  test('draft-07 schemas validate with the draft-07 rules', async function (assert) {
    const schema = {
      $schema: 'http://json-schema.org/draft-07/schema#',
      definitions: { name: { type: 'string', minLength: 2 } },
      type: 'object',
      properties: { name: { $ref: '#/definitions/name' } },
    }
    const errors = await check(jsonSchema(schema), { name: 'A' })
    assert.deepEqual(errors, { name: ['Enter 2 characters or more'] })
  })

  test('the message option replaces the text of an issue', async function (assert) {
    const errors = await check(
      jsonSchema(signup, {
        message: ({ keyword, path }) =>
          keyword === 'minLength' && path.join('.') === 'name' ? 'Too short' : undefined,
      }),
      { name: 'A', email: 'ada@example.com' },
    )
    assert.deepEqual(errors, { name: ['Too short'] })
  })

  test('with a context, the app translator translates the messages', async function (assert) {
    registerTranslator({
      locale: 'fr',
      t: (message: Message, values?: Record<string, unknown>) =>
        `fr:${message.id}:${String(values?.['limit'] ?? '')}`,
    })
    const context = {}
    setOwner(context, this.owner)
    const errors = await check(jsonSchema(signup, { context }), {
      name: 'A',
      email: 'ada@example.com',
    })
    assert.deepEqual(errors, { name: ['fr:formwright.jsonSchema.minLength:2'] })
  })

  test('a form with the validator blocks the submit and shows each error on its field', async function (assert) {
    const model = { name: 'A', email: 'ada@' }
    let saved = false
    const save = () => {
      saved = true
    }
    const validator = jsonSchema(signup)
    const ui = new TestForm()

    await render(
      <template>
        <Form @model={{model}} @validator={{validator}} @onSubmit={{save}} as |f|>
          <f.Field @for="name" @label="Name" />
          <f.Field @for="email" @control="email" @label="Email" />
          <f.Submit />
        </Form>
      </template>,
    )

    await ui.submit()
    assert.false(saved)
    assert.deepEqual(ui.name.errors, ['Enter 2 characters or more'])
    assert.deepEqual(ui.email.errors, ['Enter a valid email address'])
  })

  test('draft-07 dependencies put their errors on the dependent property', async function (assert) {
    const schema = {
      $schema: 'http://json-schema.org/draft-07/schema#',
      type: 'object',
      properties: { creditCard: { type: 'string' }, billingAddress: { type: 'string' } },
      dependencies: {
        creditCard: ['billingAddress'],
        gift: { properties: { message: { minLength: 3 } } },
      },
    }
    const validator = jsonSchema(schema)
    assert.deepEqual(await check(validator, { creditCard: '4111' }), {
      billingAddress: ['Required'],
    })
    assert.deepEqual(await check(validator, { gift: true, message: 'x' }), {
      message: ['Enter 3 characters or more'],
    })
    assert.deepEqual(await check(validator, { creditCard: '4111', gift: true, message: 'x' }), {
      billingAddress: ['Required'],
      message: ['Enter 3 characters or more'],
    })
  })

  test('an item that matches two branches keeps its error next to an item that matches none', async function (assert) {
    const schema = {
      properties: { codes: { items: { oneOf: [{ minLength: 3 }, { pattern: '^a' }] } } },
    }
    assert.deepEqual(await check(jsonSchema(schema), { codes: ['abcd', 'x'] }), {
      'codes.0': ['The value matches more than one option'],
      'codes.1': ['Enter 3 characters or more'],
    })
  })

  test('a failed oneOf keeps the branch of the const or the type that the value has', async function (assert) {
    const card = {
      type: 'object',
      required: ['number', 'expiry'],
      properties: { kind: { const: 'card' } },
    }
    const cash = { type: 'object', properties: { kind: { const: 'cash' } } }
    const schema = {
      type: 'object',
      properties: {
        payment: { oneOf: [cash, card] },
        code: { anyOf: [{ type: 'null' }, { type: 'string', minLength: 3 }] },
      },
    }
    const errors = await check(jsonSchema(schema), { payment: { kind: 'card' }, code: 'x' })
    assert.deepEqual(errors, {
      'payment.number': ['Required'],
      'payment.expiry': ['Required'],
      code: ['Enter 3 characters or more'],
    })
  })

  test('each item of a list keeps the errors of its own branch of a oneOf', async function (assert) {
    const branch = (kind: string, key: string) => ({
      type: 'object',
      required: [key],
      properties: { kind: { const: kind } },
    })
    const schema = {
      type: 'object',
      properties: {
        payments: {
          type: 'array',
          items: { oneOf: [branch('card', 'number'), branch('bank', 'iban')] },
        },
      },
    }
    const errors = await check(jsonSchema(schema), {
      payments: [{ kind: 'card' }, { kind: 'bank' }],
    })
    assert.deepEqual(errors, {
      'payments.0.number': ['Required'],
      'payments.1.iban': ['Required'],
    })
  })

  test('each keyword has its message', async function (assert) {
    const cases: [object, unknown, string][] = [
      [{ type: 'number' }, 'x', 'Enter a number'],
      [{ type: ['null', 'boolean'] }, 'x', 'Choose yes or no'],
      [{ type: 'object' }, 'x', 'Enter a valid value'],
      [{ type: ['null', 'string'] }, 1, 'Enter a text value'],
      [{ format: 'uuid' }, 'x', 'Enter a valid uuid'],
      [{ format: 'date-time' }, 'x', 'Enter a valid date and time'],
      [{ enum: ['a'] }, 'x', 'Choose one of the options'],
      [{ maxLength: 1 }, 'xx', 'Enter 1 character or fewer'],
      [{ minProperties: 1 }, {}, 'Enter a valid value'],
      [
        { oneOf: [{ minLength: 1 }, { maxLength: 9 }] },
        'x',
        'The value matches more than one option',
      ],
    ]
    for (const [rule, value, message] of cases) {
      const errors = await check(jsonSchema({ properties: { at: rule } }), { at: value })
      assert.deepEqual(errors, { at: [message] }, JSON.stringify(rule))
    }
  })
})
