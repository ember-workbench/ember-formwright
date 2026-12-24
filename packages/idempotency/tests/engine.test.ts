// The hooks of the engine that the framework adapters use: the limits, the methods, a route
// that requires a key, the user of the framework, and the logger of the framework.
import { describe, test } from 'node:test'
import assert from 'node:assert/strict'
import { DEFAULTS, IdempotencyEngine, MemoryStore, logEvents, userId } from '../src/index.ts'
import type { EngineRequest, IdempotencyEvent } from '../src/index.ts'

function request(init: Partial<EngineRequest> = {}): EngineRequest {
  return {
    method: 'POST',
    path: '/orders',
    target: '/orders',
    key: null,
    scope: () => 'anonymous',
    body: () => new Uint8Array(0),
    ...init,
  }
}

describe('IdempotencyEngine for an adapter', () => {
  test('gives its limits, with the defaults', () => {
    const engine = new IdempotencyEngine({ store: new MemoryStore() })
    assert.equal(engine.maxBodyBytes, DEFAULTS.maxBodyBytes)
    assert.equal(engine.maxResponseBytes, DEFAULTS.maxResponseBytes)
    const custom = new IdempotencyEngine({
      store: new MemoryStore(),
      maxBodyBytes: 10,
      maxResponseBytes: 20,
    })
    assert.equal(custom.maxBodyBytes, 10)
    assert.equal(custom.maxResponseBytes, 20)
  })

  test('tells which methods it protects, in any case', () => {
    const engine = new IdempotencyEngine({ store: new MemoryStore(), methods: ['post', 'PUT'] })
    assert.equal(engine.protects('POST'), true)
    assert.equal(engine.protects('put'), true)
    assert.equal(engine.protects('PATCH'), false)
  })

  test('a request with required refuses no key, also when the option does not', async () => {
    const engine = new IdempotencyEngine({ store: new MemoryStore(), onEvent: () => undefined })
    const begin = await engine.begin(request({ required: true }))
    assert.equal(begin.action, 'respond')
    assert.equal(begin.action === 'respond' && begin.response.status, 400)
    assert.deepEqual(await engine.begin(request()), { action: 'pass' })
  })

  test('required as a list or a function applies to the matching routes only', async () => {
    const onEvent = () => undefined
    const list = new IdempotencyEngine({ store: new MemoryStore(), required: ['/orders'], onEvent })
    const fn = new IdempotencyEngine({
      store: new MemoryStore(),
      required: (path, method) => path === '/orders' && method === 'POST',
      onEvent,
    })
    for (const engine of [list, fn]) {
      const refused = await engine.begin(request())
      assert.equal(refused.action === 'respond' && refused.response.status, 400)
      const other = request({ path: '/other', target: '/other' })
      assert.deepEqual(await engine.begin(other), { action: 'pass' })
    }
  })

  test('refuses an invalid key, and passes a method that it does not protect', async () => {
    const engine = new IdempotencyEngine({ store: new MemoryStore(), onEvent: () => undefined })
    const invalid = await engine.begin(request({ key: 'short' }))
    assert.equal(invalid.action === 'respond' && invalid.response.status, 400)
    const get = await engine.begin(request({ method: 'get', key: 'short' }))
    assert.deepEqual(get, { action: 'pass' })
  })

  test('passes a body over the limit, from its length or from its bytes', async () => {
    const events: string[] = []
    const engine = new IdempotencyEngine({
      store: new MemoryStore(),
      maxBodyBytes: 4,
      onEvent: event => events.push(event.type),
    })
    const key = '"8e03978e-40d5-43e8-bc93-6894a57f9324"'
    const byLength = request({ key, contentLength: 5, body: () => assert.fail('no read') })
    assert.deepEqual(await engine.begin(byLength), { action: 'pass' })
    const byBytes = request({ key, body: () => new Uint8Array(5) })
    assert.deepEqual(await engine.begin(byBytes), { action: 'pass' })
    assert.deepEqual(events, ['too-large', 'too-large'])
  })

  test('required on the request does not turn the option off', async () => {
    const engine = new IdempotencyEngine({
      store: new MemoryStore(),
      required: true,
      onEvent: () => undefined,
    })
    const begin = await engine.begin(request({ required: false }))
    assert.equal(begin.action === 'respond' && begin.response.status, 400)
  })

  test('required on the request reports the anonymous scope', async () => {
    const events: IdempotencyEvent[] = []
    const engine = new IdempotencyEngine({
      store: new MemoryStore(),
      onEvent: event => events.push(event),
    })
    await engine.begin(request({ required: true, key: '"8e03978e-40d5-43e8-bc93-6894a57f9324"' }))
    assert.ok(events.some(e => e.type === 'anonymous-scope'))
  })
})

describe('userId', () => {
  test('reads the id of a user object, else its sub claim', () => {
    assert.equal(userId({ id: 42, name: 'Ada' }), '42')
    assert.equal(userId({ id: 'u-7' }), 'u-7')
    assert.equal(userId({ sub: 'auth0|123' }), 'auth0|123')
    assert.equal(userId({ id: 'u-7', sub: 'other' }), 'u-7')
  })

  test('takes a string or a number as the id', () => {
    assert.equal(userId('ada'), 'ada')
    assert.equal(userId(7), '7')
  })

  test('gives no id for no user, an empty id or an object id', () => {
    for (const user of [undefined, null, '', {}, { id: '' }, { id: { nested: 1 } }, { id: null }]) {
      assert.equal(userId(user), undefined, JSON.stringify(user))
    }
  })
})

describe('logEvents', () => {
  const event = (type: IdempotencyEvent['type']): IdempotencyEvent => ({
    type,
    method: 'POST',
    path: '/orders',
    storeKey: 'a'.repeat(64),
    duration: 1.234,
  })

  test('writes one debug line for each event, and a warning for the two that need an action', () => {
    const lines: Array<[string, string]> = []
    const onEvent = logEvents({
      debug: line => lines.push(['debug', line]),
      warn: line => lines.push(['warn', line]),
    })
    onEvent(event('claimed'))
    onEvent(event('too-large'))
    onEvent(event('anonymous-scope'))
    assert.deepEqual(
      lines.map(([level]) => level),
      ['debug', 'warn', 'warn'],
    )
    assert.equal(lines[0]?.[1], `[idempotency] claimed POST /orders ${'a'.repeat(64)} (1.23 ms)`)
    assert.match(
      lines[1]?.[1] ?? '',
      /^\[idempotency\] POST \/orders: the body is over maxBodyBytes/,
    )
  })
})
