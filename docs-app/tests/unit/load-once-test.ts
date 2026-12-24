import { module, test } from 'qunit'
import { loadOnce } from 'docs-app/load-once'

module('Unit | loadOnce', function () {
  test('it loads one time, also for calls at the same time', async function (assert) {
    let loads = 0
    const load = loadOnce(async () => ++loads)
    assert.deepEqual(await Promise.all([load(), load()]), [1, 1])
    assert.strictEqual(await load(), 1)
  })

  test('after a load that fails, the next call loads again', async function (assert) {
    let loads = 0
    const load = loadOnce(async () => {
      if (++loads === 1) throw new Error('offline')
      return loads
    })
    await assert.rejects(load(), /offline/)
    assert.strictEqual(await load(), 2)
  })
})
