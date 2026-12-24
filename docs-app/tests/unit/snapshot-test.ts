import { module, test } from 'qunit'
import { tracked } from '@glimmer/tracking'
import { Enum } from '@real-enums/core'
import { snapshot } from 'docs-app/snapshot'

class Status extends Enum {
  static Open = Status.of('open')
}

class Base {
  @tracked city = 'Rotterdam'
  get label(): string {
    return 'base'
  }
}

class Warehouse extends Base {
  own = 1
  @tracked size: number | null = null
  override get label(): string {
    return `in ${this.city}`
  }
  get toString(): () => string {
    return () => 'a getter with the name of a member of Object'
  }
  save(): void {}
}

module('Unit | snapshot', function () {
  test('plain values, dates and enum members', function (assert) {
    assert.strictEqual(snapshot(null), null)
    assert.strictEqual(snapshot('x'), 'x')
    assert.strictEqual(snapshot(undefined), undefined)
    assert.strictEqual(snapshot(new Date(0)), '1970-01-01T00:00:00.000Z')
    assert.strictEqual(snapshot(Status.Open), 'open')
    assert.deepEqual(snapshot([1, { a: [null] }]), [1, { a: [null] }])
  })

  test('the tracked fields and the getters of a class, and no methods', function (assert) {
    const copy = snapshot(new Warehouse()) as object
    assert.deepEqual(copy, { own: 1, size: null, label: 'in Rotterdam', city: 'Rotterdam' })
    assert.deepEqual(Object.keys(copy), ['own', 'label', 'size', 'city'], 'own fields come first')
  })

  test('an object inside itself is circular', function (assert) {
    const node: Record<string, unknown> = { name: 'a' }
    node['self'] = node
    node['list'] = [node]
    assert.deepEqual(snapshot(node), { name: 'a', self: '[circular]', list: ['[circular]'] })
  })

  test('an object in two places is not circular', function (assert) {
    const user = { name: 'Ada' }
    assert.deepEqual(snapshot({ owner: user, watchers: [user, user] }), {
      owner: { name: 'Ada' },
      watchers: [{ name: 'Ada' }, { name: 'Ada' }],
    })
  })
})
