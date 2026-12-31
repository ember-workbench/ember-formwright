// The request handler and the legacy adapter mixin, with a fake of `@ember-formwright/ember`
// (the real package needs Ember to load).
import { describe, test, mock } from 'node:test'
import assert from 'node:assert/strict'

class FakeIdempotencyError extends Error {
  type: string
  status: number
  retryAfter: number | undefined
  constructor(type: string, status: number, title?: string, retryAfter?: number) {
    super(title)
    this.type = type
    this.status = status
    this.retryAfter = retryAfter
  }
}
mock.module('@ember-formwright/ember', {
  namedExports: {
    IdempotencyError: FakeIdempotencyError,
    idempotencyHeaders: (key: string) => ({ 'Idempotency-Key': `"${key}"` }),
  },
})
const { idempotencyHandler, idempotentAdapter, saveOptions } = await import('../src/idempotency.ts')

const TYPE = 'https://example.test/idempotency.md#in-progress'
const problem = (status: number, retryAfter?: string, type = TYPE) => ({
  status,
  content: { type, title: 'Busy' },
  response: { headers: new Headers(retryAfter ? { 'retry-after': retryAfter } : {}) },
})

/** Replaces `setTimeout` so that a wait ends at once, and records each wait. */
function fastTimers(): number[] {
  const waits: number[] = []
  mock.method(globalThis, 'setTimeout', (fn: () => void, ms: number) => {
    waits.push(ms)
    fn()
    return 0
  })
  return waits
}

describe('saveOptions', () => {
  test('reads the key only when asked', () => {
    let reads = 0
    const options = saveOptions({
      get idempotencyKey() {
        reads++
        return 'k1'
      },
    })
    assert.equal(reads, 0)
    assert.equal(options.adapterOptions.idempotencyKey, 'k1')
    assert.equal(reads, 1)
  })
})

describe('idempotencyHandler', () => {
  const save = (key?: string) => ({
    op: 'updateRecord',
    data: { options: { adapterOptions: { idempotencyKey: key } } },
  })

  test('sends a request with no key on, with no change', async () => {
    const request = { op: 'query' }
    let seen: unknown
    const result = await idempotencyHandler.request({ request }, async next => {
      seen = next
      return 'ok'
    })
    assert.equal(result, 'ok')
    assert.equal(seen, request)
  })

  test('ignores the key of an operation that is not a save', async () => {
    const request = { ...save('k1'), op: 'deleteRecord' }
    let seen: unknown
    await idempotencyHandler.request({ request }, async next => (seen = next))
    assert.equal(seen, request)
  })

  test('adds the header to a create and an update', async () => {
    for (const op of ['createRecord', 'updateRecord']) {
      let headers: Headers | undefined
      await idempotencyHandler.request({ request: { ...save('k1'), op } }, async next => {
        headers = next.headers
      })
      assert.equal(headers?.get('Idempotency-Key'), '"k1"')
    }
  })

  test('keeps the header of a request, and retries it', async () => {
    const waits = fastTimers()
    const headers = new Headers({ 'Idempotency-Key': '"own"' })
    let tries = 0
    const result = await idempotencyHandler.request({ request: { headers } }, async next => {
      assert.equal(next.headers?.get('Idempotency-Key'), '"own"')
      if (++tries === 1) throw problem(409, '2')
      return 'done'
    })
    assert.equal(result, 'done')
    assert.deepEqual(waits, [2000])
    mock.restoreAll()
  })

  test('waits one second when Retry-After is missing', async () => {
    const waits = fastTimers()
    let tries = 0
    await idempotencyHandler.request({ request: save('k1') }, async () => {
      if (++tries === 1) throw problem(409)
    })
    assert.deepEqual(waits, [1000])
    mock.restoreAll()
  })

  test('throws the problem after 3 retries', async () => {
    const waits = fastTimers()
    let tries = 0
    await assert.rejects(
      idempotencyHandler.request({ request: save('k1') }, async () => {
        tries++
        throw problem(409, '1')
      }),
      (error: FakeIdempotencyError) =>
        error instanceof FakeIdempotencyError && error.status === 409 && error.message === 'Busy',
    )
    assert.equal(tries, 4)
    assert.equal(waits.length, 3)
    mock.restoreAll()
  })

  test('throws another problem at once, with its Retry-After', async () => {
    let tries = 0
    await assert.rejects(
      idempotencyHandler.request({ request: save('k1') }, async () => {
        tries++
        throw problem(422, '7')
      }),
      (error: FakeIdempotencyError) => error.status === 422 && error.retryAfter === 7,
    )
    assert.equal(tries, 1)
  })

  test('throws an error that is not a problem of the protocol as it is', async () => {
    const cases = [
      new Error('network'),
      problem(500, undefined, 'https://example.test/other'),
      problem(200),
      undefined,
    ]
    for (const error of cases) {
      await assert.rejects(
        idempotencyHandler.request({ request: save('k1') }, async () => {
          throw error
        }),
        (thrown: unknown) => thrown === error,
      )
    }
  })
})

describe('idempotentAdapter', () => {
  class Base {
    options: Array<Record<string, string> | undefined> = []
    calls = 0
    failures: unknown[] = []
    async createRecord(_store: never, _type: never, snapshot: never) {
      return this.send('create', snapshot)
    }
    async updateRecord(_store: never, _type: never, snapshot: never) {
      return this.send('update', snapshot)
    }
    async send(label: string, _snapshot: unknown) {
      this.calls++
      const built = this.ajaxOptions('/x', 'POST') as { headers?: Record<string, string> }
      this.options.push(built.headers)
      const failure = this.failures.shift()
      if (failure) throw failure
      return label
    }
    ajaxOptions(_url: string, _method: string, options: object = {}) {
      return options
    }
    handleResponse(status: number, _headers: Record<string, string>, payload: unknown) {
      return { status, payload }
    }
  }
  const Adapter = idempotentAdapter(Base as never) as unknown as typeof Base
  const snapshot = (key?: string) => ({ adapterOptions: { idempotencyKey: key } }) as never

  test('adds the header while a create or an update builds its request', async () => {
    const adapter = new Adapter()
    assert.equal(await adapter.createRecord(0 as never, 0 as never, snapshot('k1')), 'create')
    assert.equal(await adapter.updateRecord(0 as never, 0 as never, snapshot('k2')), 'update')
    assert.deepEqual(adapter.options, [
      { 'Idempotency-Key': '"k1"' },
      { 'Idempotency-Key': '"k2"' },
    ])
    assert.deepEqual(adapter.ajaxOptions('/x', 'GET'), {})
  })

  test('adds no header with no key', async () => {
    const adapter = new Adapter()
    await adapter.createRecord(0 as never, 0 as never, snapshot())
    assert.deepEqual(adapter.options, [undefined])
    await adapter.createRecord(0 as never, 0 as never, { adapterOptions: undefined } as never)
    assert.equal(adapter.options.length, 2)
  })

  test('merges the key into the headers of the options', async () => {
    class WithHeaders extends Base {
      async send(label: string) {
        const options = { headers: { Authorization: 'Bearer t' } }
        const built = this.ajaxOptions('/x', 'POST', options) as {
          headers?: Record<string, string>
        }
        this.options.push(built.headers)
        return label
      }
    }
    const adapter = new (idempotentAdapter(WithHeaders as never) as unknown as typeof Base)()
    await adapter.createRecord(0 as never, 0 as never, snapshot('k1'))
    assert.deepEqual(adapter.options, [{ Authorization: 'Bearer t', 'Idempotency-Key': '"k1"' }])
    // The key is set only during a save: a plain call has no key.
    assert.deepEqual(adapter.ajaxOptions('/x', 'POST', { headers: { A: 'b' } } as never), {
      headers: { A: 'b' },
    })
  })

  test('returns the problem of a response, else the response of the base', () => {
    const adapter = new Adapter()
    const error = adapter.handleResponse(409, { 'retry-after': '3' }, { type: TYPE, title: 'Busy' })
    assert.ok(error instanceof FakeIdempotencyError)
    assert.equal((error as unknown as FakeIdempotencyError).retryAfter, 3)
    assert.deepEqual(adapter.handleResponse(200, {}, { type: TYPE }), {
      status: 200,
      payload: { type: TYPE },
    })
    assert.deepEqual(adapter.handleResponse(409, {}, null), { status: 409, payload: null })
  })

  test('sends a save again after a thrown 409 problem, with the key each time', async () => {
    const waits = fastTimers()
    const adapter = new Adapter()
    adapter.failures = [new FakeIdempotencyError(TYPE, 409, 'Busy', 1)]
    assert.equal(await adapter.updateRecord(0 as never, 0 as never, snapshot('k1')), 'update')
    assert.equal(adapter.calls, 2)
    assert.deepEqual(adapter.options, [
      { 'Idempotency-Key': '"k1"' },
      { 'Idempotency-Key': '"k1"' },
    ])
    assert.deepEqual(waits, [1000])
    mock.restoreAll()
  })

  test('throws a save error that is not a problem as it is', async () => {
    const adapter = new Adapter()
    const error = new Error('boom')
    adapter.failures = [error]
    await assert.rejects(
      adapter.createRecord(0 as never, 0 as never, snapshot('k1')),
      (thrown: unknown) => thrown === error,
    )
    assert.equal(adapter.calls, 1)
  })
})
