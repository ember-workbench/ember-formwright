// The Fetch API middleware, against the requirements FR-6 to FR-13 and NFR-2 of the PRD.
import { describe, test } from 'node:test'
import assert from 'node:assert/strict'
import { MemoryStore, withIdempotency } from '../src/index.ts'
import type { IdempotencyEvent, FetchIdempotencyOptions } from '../src/index.ts'

const KEY = '8e03978e-40d5-43e8-bc93-6894a57f9324'
const DOCS = 'https://ember-workbench.dev/formwright/guide/going-further/idempotency.md'

interface Setup {
  status?: number | (() => number)
  delay?: number
  /** Runs in the handler, before its response. It gets the number of the call. */
  during?: (call: number) => Promise<void>
  headers?: Record<string, string>
  body?: string
  throws?: boolean
}

function app(setup: Setup = {}, options: Partial<FetchIdempotencyOptions> = {}) {
  const store = options.store ?? new MemoryStore()
  const events: IdempotencyEvent[] = []
  let count = 0
  const handler = async (request: Request) => {
    count += 1
    const text = await request.text()
    if (setup.delay) await new Promise(resolve => setTimeout(resolve, setup.delay))
    await setup.during?.(count)
    if (setup.throws) throw new Error('boom')
    const status = typeof setup.status === 'function' ? setup.status() : (setup.status ?? 201)
    return new Response(setup.body ?? JSON.stringify({ id: 40 + count, echo: text }), {
      status,
      headers: { 'Content-Type': 'application/json', ...setup.headers },
    })
  }
  const fetch = withIdempotency(handler, {
    onEvent: event => events.push(event),
    ...options,
    store,
  })
  return {
    fetch,
    store,
    events,
    get count() {
      return count
    },
  }
}

function post(
  body: unknown = { sku: 'TBL-OAK-180', qty: 1 },
  init: RequestInit = {},
  path = '/orders',
) {
  return new Request(`http://localhost${path}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'Idempotency-Key': `"${KEY}"` },
    body: JSON.stringify(body),
    ...init,
  })
}

async function problemOf(response: Response) {
  assert.equal(response.headers.get('content-type'), 'application/problem+json')
  return (await response.json()) as { type: string; status: number }
}

describe('withIdempotency', () => {
  test('FR-6: a new key runs the handler one time', async () => {
    const a = app()
    const response = await a.fetch(post())
    assert.equal(response.status, 201)
    assert.equal(response.headers.get('idempotent-replayed'), null)
    assert.equal((await response.json()).id, 41)
    assert.equal(a.count, 1)
    assert.deepEqual(
      a.events.map(e => e.type),
      ['claimed', 'saved'],
    )
  })

  test('FR-7: a retry gets the saved response, and the handler does not run', async () => {
    const a = app({ headers: { Location: '/orders/41' } })
    const first = await a.fetch(post())
    const firstBody = await first.text()
    const retry = await a.fetch(post())
    assert.equal(retry.status, 201)
    assert.equal(retry.headers.get('location'), '/orders/41')
    assert.equal(retry.headers.get('idempotent-replayed'), 'true')
    assert.equal(await retry.text(), firstBody)
    assert.equal(a.count, 1)
    assert.equal(a.events.at(-1)?.type, 'replayed')
  })

  test('FR-8: a retry during the first request gets 409 with Retry-After', async () => {
    const a = app({ delay: 200 })
    const first = a.fetch(post())
    await new Promise(resolve => setTimeout(resolve, 20))
    const second = await a.fetch(post())
    assert.equal(second.status, 409)
    assert.equal(second.headers.get('retry-after'), '1')
    assert.equal((await problemOf(second)).type, `${DOCS}#in-progress`)
    assert.equal((await first).status, 201)
    assert.equal(a.count, 1)
  })

  test('FR-9: a key with a different payload gets 422, and the handler does not run', async () => {
    const a = app()
    await a.fetch(post({ qty: 1 }))
    const reused = await a.fetch(post({ qty: 2 }))
    assert.equal(reused.status, 422)
    assert.equal((await problemOf(reused)).type, `${DOCS}#key-reused`)
    assert.equal(a.count, 1)
  })

  test('FR-9: a different payload during the first request also gets 422', async () => {
    const a = app({ delay: 100 })
    const first = a.fetch(post({ qty: 1 }))
    await new Promise(resolve => setTimeout(resolve, 10))
    const reused = await a.fetch(post({ qty: 2 }))
    assert.equal(reused.status, 422)
    await first
  })

  test('FR-10: a required route refuses a request with no key', async () => {
    const a = app({}, { required: ['/payments'] })
    const response = await a.fetch(post({}, { headers: {} }, '/payments'))
    assert.equal(response.status, 400)
    assert.equal((await problemOf(response)).type, `${DOCS}#missing-key`)
    assert.equal(a.count, 0)
  })

  test('FR-10: required: true covers each route', async () => {
    const a = app({}, { required: true })
    assert.equal((await a.fetch(post({}, { headers: {} }))).status, 400)
  })

  test('FR-10: each route refuses a key out of the format', async () => {
    const a = app()
    const response = await a.fetch(post({}, { headers: { 'Idempotency-Key': '"abc"' } }))
    assert.equal(response.status, 400)
    assert.equal((await problemOf(response)).type, `${DOCS}#invalid-key`)
    assert.equal(a.count, 0)
  })

  test('FR-10: a route that is not required runs with no key', async () => {
    const a = app()
    const response = await a.fetch(post({}, { headers: {} }))
    assert.equal(response.status, 201)
    assert.equal(a.count, 1)
    const again = await a.fetch(post({}, { headers: {} }))
    assert.equal(again.status, 201)
    assert.equal(a.count, 2)
  })

  test('a method out of the list runs with no protection', async () => {
    const a = app()
    const put = (await a.fetch(post({}, { method: 'PUT' }))).status
    await a.fetch(post({}, { method: 'PUT' }))
    assert.equal(put, 201)
    assert.equal(a.count, 2)
  })

  test('the methods option adds a method', async () => {
    const a = app({}, { methods: ['POST', 'PUT'] })
    await a.fetch(post({}, { method: 'PUT' }))
    const replay = await a.fetch(post({}, { method: 'PUT' }))
    assert.equal(replay.headers.get('idempotent-replayed'), 'true')
    assert.equal(a.count, 1)
  })

  test('FR-11: a key is scoped to the principal', async () => {
    const store = new MemoryStore()
    const a = app({}, { store, scope: request => request.headers.get('x-user') ?? undefined })
    await a.fetch(post({}, { headers: { 'Idempotency-Key': KEY, 'X-User': 'a' } }))
    const b = await a.fetch(post({}, { headers: { 'Idempotency-Key': KEY, 'X-User': 'b' } }))
    assert.equal(b.headers.get('idempotent-replayed'), null)
    assert.equal(a.count, 2)
  })

  test('FR-11: with no scope hook, the Authorization header is the scope', async () => {
    const a = app()
    const as = (token: string) =>
      post({}, { headers: { 'Idempotency-Key': KEY, Authorization: `Bearer ${token}` } })
    await a.fetch(as('a'))
    await a.fetch(as('b'))
    assert.equal(a.count, 2)
    const replay = await a.fetch(as('a'))
    assert.equal(replay.headers.get('idempotent-replayed'), 'true')
    assert.equal(a.count, 2)
  })

  test('FR-11: a key is scoped to the method and the path', async () => {
    const a = app({}, { methods: ['POST', 'PATCH'] })
    await a.fetch(post({}))
    await a.fetch(post({}, {}, '/invoices'))
    await a.fetch(post({}, { method: 'PATCH' }))
    assert.equal(a.count, 3)
  })

  test('FR-12: a server error releases the key', async () => {
    const statuses = [500, 201]
    const a = app({ status: () => statuses.shift() ?? 201 })
    assert.equal((await a.fetch(post())).status, 500)
    const retry = await a.fetch(post())
    assert.equal(retry.status, 201)
    assert.equal(retry.headers.get('idempotent-replayed'), null)
    assert.equal(a.count, 2)
    assert.ok(a.events.some(e => e.type === 'released'))
  })

  for (const status of [408, 425, 429]) {
    test(`FR-12: a ${status} releases the key`, async () => {
      const statuses = [status, 201]
      const a = app({ status: () => statuses.shift() ?? 201 })
      await a.fetch(post())
      assert.equal((await a.fetch(post())).status, 201)
      assert.equal(a.count, 2)
    })
  }

  test('FR-12: an exception releases the key and goes on to the caller', async () => {
    const a = app({ throws: true })
    await assert.rejects(a.fetch(post()), /boom/)
    await assert.rejects(a.fetch(post()), /boom/)
    assert.equal(a.count, 2)
  })

  test('FR-12: saveServerErrors saves a 500', async () => {
    const statuses = [500, 201]
    const a = app({ status: () => statuses.shift() ?? 201 }, { saveServerErrors: true })
    await a.fetch(post())
    const retry = await a.fetch(post())
    assert.equal(retry.status, 500)
    assert.equal(retry.headers.get('idempotent-replayed'), 'true')
    assert.equal(a.count, 1)
  })

  test('a 4xx of the handler is saved', async () => {
    const a = app({ status: 404 })
    await a.fetch(post())
    const retry = await a.fetch(post())
    assert.equal(retry.status, 404)
    assert.equal(retry.headers.get('idempotent-replayed'), 'true')
    assert.equal(a.count, 1)
  })

  test('FR-13: a record expires after the ttl', async () => {
    let now = 0
    const a = app({}, { store: new MemoryStore({ now: () => now }), ttl: 1_000 })
    await a.fetch(post())
    now = 1_001
    assert.equal((await a.fetch(post())).headers.get('idempotent-replayed'), null)
    assert.equal(a.count, 2)
  })

  test('FR-13: a lock expires after lockTimeout', async () => {
    let now = 0
    const during: Response[] = []
    const a = app(
      {
        during: async call => {
          if (call !== 1) return
          // The first request is still in the handler, so its lock is in the store.
          for (now of [2_000, 2_001]) during.push(await a.fetch(post()))
        },
      },
      { store: new MemoryStore({ now: () => now }), lockTimeout: 2_000 },
    )
    assert.equal((await a.fetch(post())).status, 201)
    assert.deepEqual(
      during.map(response => response.status),
      [409, 201],
    )
    assert.equal(during[1]?.headers.get('idempotent-replayed'), null)
    assert.equal(a.count, 2)
  })

  test('NFR-2: a replay has the allowed headers, and never Set-Cookie', async () => {
    const a = app({
      headers: { Location: '/orders/41', 'Set-Cookie': 'session=abc', 'X-Request-Id': 'r1' },
    })
    await a.fetch(post())
    const retry = await a.fetch(post())
    assert.equal(retry.headers.get('location'), '/orders/41')
    assert.equal(retry.headers.get('set-cookie'), null)
    assert.equal(retry.headers.get('x-request-id'), null)
  })

  test('saveHeaders keeps more headers', async () => {
    const a = app({ headers: { 'X-Request-Id': 'r1' } }, { saveHeaders: ['X-Request-Id'] })
    await a.fetch(post())
    assert.equal((await a.fetch(post())).headers.get('x-request-id'), 'r1')
  })

  test('a response over maxResponseBytes replays its status and headers with an empty body', async () => {
    const a = app(
      { body: 'x'.repeat(2_000), headers: { Location: '/orders/41' } },
      {
        maxResponseBytes: 1_000,
      },
    )
    const first = await a.fetch(post())
    assert.equal((await first.text()).length, 2_000)
    const retry = await a.fetch(post())
    assert.equal(retry.status, 201)
    assert.equal(retry.headers.get('location'), '/orders/41')
    assert.equal(await retry.text(), '')
  })

  test('a body over maxBodyBytes passes with no protection, and reports too-large', async () => {
    const a = app({}, { maxBodyBytes: 10 })
    await a.fetch(post({ note: 'a long body' }))
    await a.fetch(post({ note: 'a long body' }))
    assert.equal(a.count, 2)
    assert.ok(a.events.some(e => e.type === 'too-large'))
  })

  test('the handler gets the body', async () => {
    const a = app()
    const response = await a.fetch(post({ qty: 3 }))
    assert.equal((await response.json()).echo, '{"qty":3}')
  })

  test('two multipart requests with other boundaries are the same request', async () => {
    const a = app()
    const form = () => {
      const data = new FormData()
      data.set('sku', 'TBL-OAK-180')
      data.set('qty', '1')
      return new Request('http://localhost/orders', {
        method: 'POST',
        headers: { 'Idempotency-Key': KEY },
        body: data,
      })
    }
    const one = form()
    const two = form()
    assert.notEqual(one.headers.get('content-type'), two.headers.get('content-type'))
    await a.fetch(one)
    const retry = await a.fetch(two)
    assert.equal(retry.headers.get('idempotent-replayed'), 'true')
    assert.equal(a.count, 1)
  })

  test('FR-9 of the protocol: the anonymous scope on a required route is reported one time', async () => {
    const a = app({}, { required: ['/payments', '/refunds'] })
    await a.fetch(post({}, {}, '/payments'))
    await a.fetch(post({}, {}, '/refunds'))
    assert.equal(a.events.filter(e => e.type === 'anonymous-scope').length, 1)
  })

  test('an optional route with the anonymous scope reports nothing', async () => {
    const a = app()
    await a.fetch(post())
    assert.equal(a.events.filter(e => e.type === 'anonymous-scope').length, 0)
  })

  test('a required route with a user reports nothing', async () => {
    const a = app({}, { required: true, scope: () => '42' })
    await a.fetch(post())
    assert.equal(a.events.filter(e => e.type === 'anonymous-scope').length, 0)
  })

  test('each event has the route, a hashed store key and a duration', async () => {
    const a = app()
    await a.fetch(post())
    const event = a.events[0]
    assert.equal(event?.method, 'POST')
    assert.equal(event?.path, '/orders')
    assert.match(event?.storeKey ?? '', /^[0-9a-f]{64}$/)
    assert.ok((event?.duration ?? -1) >= 0)
  })
})
