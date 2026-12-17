// The Koa middleware, on a real Koa app with @koa/bodyparser after it: Koa 3 in the newest lane,
// Koa 2 in the previous lane (protocol/support.json).
import { describe, test, after } from 'node:test'
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import type { Server } from 'node:http'
import type { AddressInfo } from 'node:net'
import { Readable } from 'node:stream'
import Koa from 'koa'
import type { Context } from 'koa'
import { bodyParser } from '@koa/bodyparser'
import { MemoryStore } from '@ember-formwright/idempotency'
import { idempotency } from '../src/index.ts'
import type { KoaIdempotencyOptions } from '../src/index.ts'

const KEY = '"8e03978e-40d5-43e8-bc93-6894a57f9324"'
const servers: Server[] = []
after(() => {
  for (const server of servers) {
    server.closeAllConnections()
    server.close()
  }
})

async function listen(app: Koa): Promise<string> {
  app.silent = true
  const server = app.listen(0, '127.0.0.1')
  await new Promise(resolve => server.once('listening', resolve))
  servers.push(server)
  return `http://127.0.0.1:${(server.address() as AddressInfo).port}`
}

type Route = (ctx: Context, count: number) => void | Promise<void>

/** An app with the middleware first, then @koa/bodyparser, then one route for POST /orders. */
async function app(options: Partial<KoaIdempotencyOptions<Context>> = {}, route?: Route) {
  let count = 0
  const koa = new Koa()
  koa.use(async (ctx, next) => {
    // As koa-passport does: the user is in ctx.state before the middleware.
    const user = ctx.get('x-user')
    if (user) ctx.state.user = { id: user }
    await next()
  })
  koa.use(idempotency<Context>({ store: new MemoryStore(), onEvent: () => undefined, ...options }))
  koa.use(bodyParser())
  koa.use(async ctx => {
    count += 1
    if (route) return route(ctx, count)
    const delay = Number(ctx.get('x-delay') || 0)
    if (delay) await new Promise(resolve => setTimeout(resolve, delay))
    if (ctx.get('x-throw')) throw new Error('boom')
    ctx.status = Number(ctx.get('x-status') || 201)
    ctx.set('Location', `/orders/${40 + count}`)
    ctx.set('X-Request-Id', String(count))
    ctx.cookies.set('session', String(count))
    const body = ctx.request.body as { qty: number }
    ctx.body = {
      id: 40 + count,
      qty: body.qty,
      padding: 'x'.repeat(Number(ctx.get('x-size') || 0)),
    }
  })
  const url = await listen(koa)
  return {
    url,
    get count() {
      return count
    },
    post: (init: { body?: unknown; headers?: Record<string, string> } = {}) =>
      fetch(`${url}/orders`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'Idempotency-Key': KEY, ...init.headers },
        body: JSON.stringify(init.body ?? { qty: 1 }),
      }),
  }
}

describe('idempotency() for Koa', () => {
  test('a retry gets the saved response, and the handler runs one time', async () => {
    const a = await app()
    const first = await a.post()
    assert.equal(first.status, 201)
    const body = await first.text()
    assert.deepEqual(JSON.parse(body), { id: 41, qty: 1, padding: '' })
    assert.match(first.headers.get('set-cookie') ?? '', /session=1/)
    const retry = await a.post()
    assert.equal(retry.status, 201)
    assert.equal(retry.headers.get('idempotent-replayed'), 'true')
    assert.equal(retry.headers.get('location'), '/orders/41')
    assert.equal(retry.headers.get('content-type'), first.headers.get('content-type'))
    assert.equal(retry.headers.get('set-cookie'), null)
    assert.equal(retry.headers.get('x-request-id'), null)
    assert.equal(await retry.text(), body)
    assert.equal(a.count, 1)
  })

  test('a retry during the first request gets 409 in-progress', async () => {
    const a = await app()
    const first = a.post({ headers: { 'X-Delay': '300' } })
    await new Promise(resolve => setTimeout(resolve, 100))
    const retry = await a.post()
    assert.equal(retry.status, 409)
    assert.equal(retry.headers.get('content-type'), 'application/problem+json')
    assert.equal(retry.headers.get('retry-after'), '1')
    assert.equal((await first).status, 201)
    assert.equal(a.count, 1)
  })

  test('a key with another body gets 422 key-reused', async () => {
    const a = await app()
    await a.post({ body: { qty: 1 } })
    const reused = await a.post({ body: { qty: 2 } })
    assert.equal(reused.status, 422)
    assert.equal(
      ((await reused.json()) as { title: string }).title,
      'Idempotency-Key is already used',
    )
    assert.equal(a.count, 1)
  })

  test('a required route refuses no key and a key out of the format with 400', async () => {
    const a = await app({ required: ['/orders'] })
    const missing = await a.post({ headers: { 'Idempotency-Key': '' } })
    assert.equal(missing.status, 400)
    assert.match(((await missing.json()) as { type: string }).type, /#missing-key$/)
    const invalid = await a.post({ headers: { 'Idempotency-Key': '"abc"' } })
    assert.equal(invalid.status, 400)
    assert.match(((await invalid.json()) as { type: string }).type, /#invalid-key$/)
    assert.equal(a.count, 0)
  })

  test('a 5xx of the handler releases the key', async () => {
    const a = await app()
    assert.equal((await a.post({ headers: { 'X-Status': '503' } })).status, 503)
    assert.equal((await a.post()).status, 201)
    assert.equal(a.count, 2)
  })

  test('an exception of the handler releases the key, and goes on to Koa', async () => {
    const a = await app()
    assert.equal((await a.post({ headers: { 'X-Throw': '1' } })).status, 500)
    const retry = await a.post()
    assert.equal(retry.status, 201)
    assert.equal(retry.headers.get('idempotent-replayed'), null)
    assert.equal(a.count, 2)
  })

  test('the default scope is ctx.state.user, so two users with one key get two records', async () => {
    const a = await app()
    await a.post({ headers: { 'X-User': 'ada' } })
    await a.post({ headers: { 'X-User': 'grace' } })
    const replay = await a.post({ headers: { 'X-User': 'ada' } })
    assert.equal(replay.headers.get('idempotent-replayed'), 'true')
    assert.equal(a.count, 2)
  })

  test('the scope hook gets the Koa context', async () => {
    const a = await app({ scope: ctx => ctx.get('x-tenant') })
    await a.post({ headers: { 'X-Tenant': 'a' } })
    await a.post({ headers: { 'X-Tenant': 'b' } })
    assert.equal(a.count, 2)
  })

  test('saveHeaders keeps more headers, and the replay has the saved status', async () => {
    const a = await app({ saveHeaders: ['X-Request-Id'] })
    await a.post({ headers: { 'X-Status': '202' } })
    const retry = await a.post()
    assert.equal(retry.status, 202)
    assert.equal(retry.headers.get('x-request-id'), '1')
  })

  test('a response over maxResponseBytes replays its status and headers with an empty body', async () => {
    const a = await app({ maxResponseBytes: 100 })
    const first = await a.post({ headers: { 'X-Size': '500' } })
    assert.ok((await first.text()).length > 500)
    const retry = await a.post()
    assert.equal(retry.status, 201)
    assert.equal(retry.headers.get('location'), '/orders/41')
    assert.equal(await retry.text(), '')
  })

  test('a stream body is saved as it goes out', async () => {
    const a = await app({}, ctx => {
      ctx.status = 201
      ctx.type = 'text/csv'
      ctx.body = Readable.from(['id,qty\n', '41,1\n'])
    })
    const first = await a.post()
    assert.equal(await first.text(), 'id,qty\n41,1\n')
    const retry = await a.post()
    assert.equal(retry.headers.get('idempotent-replayed'), 'true')
    assert.equal(retry.headers.get('content-type'), first.headers.get('content-type'))
    assert.equal(await retry.text(), 'id,qty\n41,1\n')
    assert.equal(a.count, 1)
  })

  test('a status with no body replays the text that Koa sends', async () => {
    const a = await app({}, ctx => {
      ctx.status = 202
    })
    const first = await a.post()
    assert.equal(await first.text(), 'Accepted')
    const retry = await a.post()
    assert.equal(retry.status, 202)
    assert.equal(retry.headers.get('content-type'), first.headers.get('content-type'))
    assert.equal(await retry.text(), 'Accepted')
  })

  const bodies: Array<[string, Route, string]> = [
    ['a string', ctx => void (ctx.body = 'plain text'), 'plain text'],
    ['a buffer', ctx => void (ctx.body = Buffer.from('raw bytes')), 'raw bytes'],
    ['a blob', ctx => void (ctx.body = new Blob(['blob bytes'])), 'blob bytes'],
    ['a fetch response', ctx => void (ctx.body = new Response('web response')), 'web response'],
    ['a web stream', ctx => void (ctx.body = new Response('web stream').body), 'web stream'],
  ]
  for (const [name, route, text] of bodies) {
    test(`${name} body is saved and replayed`, async () => {
      const a = await app({}, route)
      const first = await a.post()
      assert.equal(await first.text(), text)
      const retry = await a.post()
      assert.equal(retry.headers.get('idempotent-replayed'), 'true')
      assert.equal(await retry.text(), text)
      assert.equal(a.count, 1)
    })
  }

  test('a stream body keeps its content-length', async () => {
    const a = await app({}, ctx => {
      ctx.set('Content-Length', '12')
      ctx.body = Readable.from(['id,qty\n', '41,1\n'])
    })
    const first = await a.post()
    assert.equal(first.headers.get('content-length'), '12')
    assert.equal(await first.text(), 'id,qty\n41,1\n')
  })

  test('a 204 status replays with no body', async () => {
    const a = await app({}, ctx => {
      ctx.status = 204
    })
    const first = await a.post()
    assert.equal(first.status, 204)
    const retry = await a.post()
    assert.equal(retry.status, 204)
    assert.equal(retry.headers.get('idempotent-replayed'), 'true')
    assert.equal(await retry.text(), '')
    assert.equal(a.count, 1)
  })

  test('a handler that writes the Node.js response itself releases the key', async () => {
    const a = await app({}, ctx => {
      ctx.respond = false
      ctx.res.statusCode = 201
      ctx.res.end('raw')
    })
    assert.equal(await (await a.post()).text(), 'raw')
    assert.equal(await (await a.post()).text(), 'raw')
    assert.equal(a.count, 2)
  })

  test('a multipart parser after the middleware gets the whole file, and a new boundary is a replay', async () => {
    let count = 0
    const koa = new Koa()
    koa.use(idempotency({ store: new MemoryStore() }))
    koa.use(async ctx => {
      count += 1
      const form = await new Response(Readable.toWeb(ctx.req) as ReadableStream, {
        headers: { 'content-type': ctx.get('content-type') },
      }).formData()
      const file = form.get('file') as File
      const bytes = new Uint8Array(await file.arrayBuffer())
      ctx.status = 201
      ctx.body = {
        note: form.get('note'),
        size: bytes.byteLength,
        sha256: createHash('sha256').update(bytes).digest('hex'),
      }
    })
    const url = await listen(koa)
    const bytes = new Uint8Array(300_000).map((_, i) => i % 251)
    const send = () => {
      const form = new FormData()
      form.set('note', 'oak')
      form.set('file', new Blob([bytes]), 'table.bin')
      return fetch(url, { method: 'POST', headers: { 'Idempotency-Key': KEY }, body: form })
    }
    assert.deepEqual(await (await send()).json(), {
      note: 'oak',
      size: bytes.byteLength,
      sha256: createHash('sha256').update(bytes).digest('hex'),
    })
    assert.equal((await send()).headers.get('idempotent-replayed'), 'true')
    assert.equal(count, 1)
  })

  test('a GET passes', async () => {
    const koa = new Koa()
    koa.use(idempotency({ store: new MemoryStore() }))
    koa.use(ctx => {
      ctx.body = 'ok'
    })
    const url = await listen(koa)
    assert.equal(await (await fetch(url, { headers: { 'Idempotency-Key': KEY } })).text(), 'ok')
  })
})
