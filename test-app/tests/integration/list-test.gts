import { module, test } from 'qunit'
import { setupRenderingTest } from 'test-app/tests/helpers'
import { render } from '@ember/test-helpers'
import { tracked } from '@glimmer/tracking'
import { a11yAudit } from 'ember-a11y-testing/test-support'
import { Form, type ErrorMap } from '@ember-formwright/ember'
import type { ListHarness } from '@ember-formwright/test-support'
import {
  FormHarness,
  InputHarness,
  NumberHarness,
  field,
  list,
  testElement,
} from '@ember-formwright/test-support'

class Line {
  @tracked sku: string
  @tracked quantity: number | null
  constructor(sku = '', quantity: number | null = 1) {
    this.sku = sku
    this.quantity = quantity
  }
}

class Order {
  @tracked customer = 'Ada'
  @tracked lines: Line[] = [new Line('OAK', 2), new Line('WALNUT', 1)]
}

class LineForm extends FormHarness {
  @field(InputHarness) declare sku: InputHarness
  @field(NumberHarness) declare quantity: NumberHarness
}

class OrderForm extends FormHarness {
  @field(InputHarness) declare customer: InputHarness
  @list(LineForm) declare lines: ListHarness<LineForm>
}

const newLine = () => new Line()

module('Integration | f.List', function (hooks) {
  setupRenderingTest(hooks)

  let ui: OrderForm
  hooks.beforeEach(function () {
    ui = new OrderForm()
  })

  test('it renders an item form for each element, and add appends a new array', async function (assert) {
    const order = new Order()
    const before = order.lines

    await render(
      <template>
        <Form @model={{order}} @name="order" as |f|>
          <f.List @for="lines" @add={{newLine}} as |l|>
            <l.Item as |item|>
              <item.Field @for="sku" @label="SKU" />
              <item.Field @for="quantity" @control="number" @label="Quantity" />
            </l.Item>
            <l.Add>Add line item</l.Add>
          </f.List>
          <span data-test-dirty>{{if f.state.isDirty "dirty" "clean"}}</span>
        </Form>
      </template>,
    )

    assert.strictEqual(ui.lines.length, 2)
    assert.strictEqual(ui.lines.item(0).sku.value, 'OAK')
    await testElement('dirty').should.readAs('clean')

    await ui.lines.add()
    assert.strictEqual(ui.lines.length, 3)
    assert.notStrictEqual(order.lines, before, 'a new array, so tracking sees the change')
    assert.strictEqual(order.lines.length, 3)
    await testElement('dirty').should.readAs('dirty')
    assert.strictEqual(
      document.activeElement,
      ui.lines.item(2).sku.control,
      'focus goes to the first control of the new item',
    )
  })

  test('an edit, then a move, then reset puts back the values and the order', async function (assert) {
    const order = new Order()
    const [oak, walnut] = order.lines

    await render(
      <template>
        <Form @model={{order}} @name="order" as |f|>
          <f.List @for="lines" @add={{newLine}} as |l|>
            <l.Item as |item|>
              <item.Field @for="sku" @label="SKU" />
              <item.Field @for="quantity" @control="number" @label="Quantity" />
              <item.MoveUp />
              <item.MoveDown />
              <item.Remove />
            </l.Item>
          </f.List>
          <span data-test-dirty>{{if f.state.isDirty "dirty" "clean"}}</span>
          <f.Reset />
        </Form>
      </template>,
    )

    await ui.lines.item(1).quantity.fillIn('5')
    await ui.lines.move(1, 0)

    assert.deepEqual(order.lines, [walnut, oak], 'the items moved')
    assert.strictEqual(ui.lines.item(0).sku.value, 'WALNUT')
    assert.strictEqual(ui.lines.item(0).quantity.value, 5, 'the edit moved with its item')
    await testElement('dirty').should.readAs('dirty')

    await ui.reset()
    assert.deepEqual(order.lines, [oak, walnut], 'the order is back')
    assert.strictEqual(walnut!.quantity, 1, 'the edit is gone')
    await testElement('dirty').should.readAs('clean')
  })

  test('remove takes an item out, and reset brings it back', async function (assert) {
    const order = new Order()
    const [oak, walnut] = order.lines

    await render(
      <template>
        <Form @model={{order}} @name="order" as |f|>
          <f.List @for="lines" @add={{newLine}} as |l|>
            <l.Item as |item|>
              <item.Field @for="sku" @label="SKU" />
              <item.Remove />
            </l.Item>
            <l.Add>Add line item</l.Add>
          </f.List>
          <f.Reset />
        </Form>
      </template>,
    )

    await ui.lines.remove(0)
    assert.deepEqual(order.lines, [walnut])
    assert.strictEqual(ui.lines.length, 1)
    await ui.lines.addButton.isFocused().should.be.true() // focus goes to the add button

    await ui.reset()
    assert.deepEqual(order.lines, [oak, walnut])
  })

  test('a root error at lines.1.quantity shows on the field of item 2', async function (assert) {
    const order = new Order()
    order.lines[1]!.quantity = null
    const rules = (o: Order): ErrorMap =>
      Object.fromEntries(
        o.lines.flatMap((line, i) =>
          line.quantity && line.quantity >= 1
            ? []
            : [[`lines.${i}.quantity`, ['Enter a quantity of 1 or more']]],
        ),
      )
    let saved = false
    const save = () => {
      saved = true
    }

    await render(
      <template>
        <Form @model={{order}} @name="order" @validator={{rules}} @onSubmit={{save}} as |f|>
          <f.List @for="lines" @add={{newLine}} as |l|>
            <l.Item as |item|>
              <item.Field @for="quantity" @control="number" @label="Quantity" />
            </l.Item>
          </f.List>
          <f.Errors />
          <f.Submit />
        </Form>
      </template>,
    )

    await ui.submit()
    assert.false(saved)
    assert.deepEqual(ui.lines.item(1).quantity.errors, ['Enter a quantity of 1 or more'])
    assert.deepEqual(ui.lines.item(0).quantity.errors, [])
    assert.deepEqual(ui.errors, [], 'the error is not shown again at the form level')
  })

  test('the empty block shows when the list has no items', async function () {
    const order = new Order()
    order.lines = []

    await render(
      <template>
        <Form @model={{order}} @name="order" as |f|>
          <f.List @for="lines" @add={{newLine}} as |l|>
            <l.Item as |item|>
              <item.Field @for="sku" @label="SKU" />
            </l.Item>
            <l.Empty><p data-test-empty>No line items yet.</p></l.Empty>
            <l.Add>Add line item</l.Add>
          </f.List>
        </Form>
      </template>,
    )

    await testElement('empty').should.not.be.absent()
    await ui.lines.add()
    await testElement('empty').should.be.absent()
  })

  test('the item buttons have names with the item number, and the list is accessible', async function (assert) {
    const order = new Order()

    await render(
      <template>
        <Form @model={{order}} @name="order" as |f|>
          <f.List @for="lines" @add={{newLine}} @legend="Line items" as |l|>
            <l.Item as |item|>
              <item.Field @for="sku" @label="SKU" />
              <item.MoveUp />
              <item.MoveDown />
              <item.Remove />
            </l.Item>
            <l.Add>Add line item</l.Add>
          </f.List>
        </Form>
      </template>,
    )

    await ui.lines.itemButton(1, 'remove').attribute('aria-label').should.equal('Remove item 2')
    await ui.lines.itemButton(1, 'up').attribute('aria-label').should.equal('Move item 2 up')
    await ui.lines.itemButton(0, 'up').isDisabled().should.be.true()
    await ui.lines.itemButton(1, 'down').isDisabled().should.be.true()
    await a11yAudit()
    assert.ok(true, 'no accessibility violations')
  })

  for (const arg of ['disabled', 'readonly'] as const) {
    test(`a ${arg} form does not add, remove or move items`, async function (assert) {
      const order = new Order()
      const isDisabled = arg === 'disabled'
      const isReadonly = arg === 'readonly'
      await render(
        <template>
          <Form
            @model={{order}}
            @name="order"
            @disabled={{isDisabled}}
            @readonly={{isReadonly}}
            as |f|
          >
            <f.List @for="lines" @add={{newLine}} as |l|>
              <l.Item as |item|>
                <item.Field @for="sku" @label="SKU" />
                <item.MoveUp />
                <item.MoveDown />
                <item.Remove />
              </l.Item>
              <l.Add />
            </f.List>
          </Form>
        </template>,
      )

      await ui.lines.addButton.isDisabled().should.be.true()
      for (const role of ['remove', 'up', 'down'] as const) {
        await ui.lines.itemButton(1, role).isDisabled().should.be.true()
      }
      assert.strictEqual(order.lines.length, 2)
    })
  }
})
