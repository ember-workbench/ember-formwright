// The Fastify plugin, on a real Fastify app: Fastify 5 in the newest lane, Fastify 4 in the
// previous lane (protocol/support.json).
import { describe, test, after } from 'node:test'
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { readFile } from 'node:fs/promises'
import { Readable } from 'node:stream'
import { createGunzip, gzipSync } from 'node:zlib'
import Fastify from 'fastify'
import type { FastifyInstance, FastifyReply, FastifyRequest } from 'fastify'
import multipart from '@fastify/multipart'
import { MemoryStore } from '@ember-formwright/idempotency'
import { idempotency } from '../src/index.ts'
import type { FastifyIdempotencyOptions } from '../src/index.ts'

const KEY = '"8e03978e-40d5-43e8-bc93-6894a57f9324"'
const apps: FastifyInstance[] = []
after(async () => {
  for (const app of apps) await app.close()
})

async function listen(app: FastifyInstance): Promise<string> {
  apps.push(app)
  return app.listen({ port: 0, host: '127.0.0.1' })
}

const header = (request: FastifyRequest, name: string) => {
  const value = request.headers[name]
  return Array.isArray(value) ? value[0] : value
}

type Route = (request: FastifyRequest, reply: FastifyReply, count: number) => unknown

/** An app with the plugin, then one route for POST /orders. */
async function app(options: Partial<FastifyIdempotencyOptions> = {}, route?: Route) {
  let count = 0
  const fastify = Fastify()
  await fastify.register(idempotency, {
    store: new MemoryStore(),
    onEvent: () => undefined,
    ...options,
  })
  fastify.post(
    '/orders',
    {
      // As @fastify/auth does: a route hook sets the user before the handler.
      preHandler: async request => {
        const user = header(request, 'x-user')
        if (user) Object.assign(request, { user: { id: user } })
      },
    },
    async (request, reply) => {
      count += 1
      if (route) return route(request, reply, count)
      const delay = Number(header(request, 'x-delay') ?? 0)
      if (delay) await new Promise(resolve => setTimeout(resolve, delay))
      const thrown = header(request, 'x-throw')
      if (thrown) throw Object.assign(new Error('boom'), { statusCode: Number(thrown) })
      reply.code(Number(header(request, 'x-status') ?? 201))
      reply.header('Location', `/orders/${40 + count}`)
      reply.header('X-Request-Id', String(count))
      reply.header('Set-Cookie', `session=${count}`)
      const body = request.body as { qty: number }
      return {
        id: 40 + count,
        qty: body.qty,
        padding: 'x'.repeat(Number(header(request, 'x-size') ?? 0)),
      }
    },
  )
  const url = await listen(fastify)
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

describe('idempotency for Fastify', () => {
  test('a retry gets the saved response, and the handler runs one time', async () => {
    const a = await app()
    const first = await a.post()
    assert.equal(first.status, 201)
    const body = await first.text()
    assert.deepEqual(JSON.parse(body), { id: 41, qty: 1, padding: '' })
    assert.equal(first.headers.get('set-cookie'), 'session=1')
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

  test('an exception of the handler releases the key, and goes on to Fastify', async () => {
    const a = await app()
    assert.equal((await a.post({ headers: { 'X-Throw': '500' } })).status, 500)
    const retry = await a.post()
    assert.equal(retry.status, 201)
    assert.equal(retry.headers.get('idempotent-replayed'), null)
    assert.equal(a.count, 2)
  })

  test('an exception releases the key also when the error handler sends a 4xx', async () => {
    const a = await app()
    assert.equal((await a.post({ headers: { 'X-Throw': '400' } })).status, 400)
    assert.equal((await a.post()).status, 201)
    assert.equal(a.count, 2)
  })

  test('the default scope is request.user from a route hook, so two users get two records', async () => {
    const a = await app()
    await a.post({ headers: { 'X-User': 'ada' } })
    await a.post({ headers: { 'X-User': 'grace' } })
    const replay = await a.post({ headers: { 'X-User': 'ada' } })
    assert.equal(replay.headers.get('idempotent-replayed'), 'true')
    assert.equal(a.count, 2)
  })

  test('the scope hook gets the Fastify request', async () => {
    const a = await app({ scope: request => header(request, 'x-tenant') })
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

  test('a stream payload is saved as it goes out', async () => {
    const a = await app({}, (_request, reply) => {
      reply.code(201).type('text/csv')
      return reply.send(Readable.from(['id,qty\n', '41,1\n']))
    })
    const first = await a.post()
    assert.equal(await first.text(), 'id,qty\n41,1\n')
    const retry = await a.post()
    assert.equal(retry.headers.get('idempotent-replayed'), 'true')
    assert.equal(retry.headers.get('content-type'), first.headers.get('content-type'))
    assert.equal(await retry.text(), 'id,qty\n41,1\n')
    assert.equal(a.count, 1)
  })

  test('a Response from the handler is saved with its status and headers', async () => {
    const a = await app(
      {},
      () =>
        new Response('made', {
          status: 202,
          headers: { 'Content-Type': 'text/plain', Location: '/jobs/7' },
        }),
    )
    assert.equal(await (await a.post()).text(), 'made')
    const retry = await a.post()
    assert.equal(retry.status, 202)
    assert.equal(retry.headers.get('location'), '/jobs/7')
    assert.equal(retry.headers.get('content-type'), 'text/plain')
    assert.equal(await retry.text(), 'made')
    assert.equal(a.count, 1)
  })

  test('a Response with no body is saved with its status and headers', async () => {
    const a = await app({}, () => new Response(null, { status: 204, headers: { 'X-Job': '9' } }))
    assert.equal((await a.post()).status, 204)
    const retry = await a.post()
    assert.equal(retry.status, 204)
    assert.equal(retry.headers.get('idempotent-replayed'), 'true')
    assert.equal(await retry.text(), '')
    assert.equal(a.count, 1)
  })

  test('a web stream payload is saved as it goes out', async () => {
    const a = await app({}, (_request, reply) => {
      reply.code(201).type('text/plain')
      return reply.send(new Response('web stream').body)
    })
    assert.equal(await (await a.post()).text(), 'web stream')
    const retry = await a.post()
    assert.equal(retry.headers.get('idempotent-replayed'), 'true')
    assert.equal(await retry.text(), 'web stream')
    assert.equal(a.count, 1)
  })

  test('a Buffer payload is saved as the handler gives it', async () => {
    const a = await app({}, (_request, reply) => {
      reply.code(201).type('application/octet-stream')
      return reply.send(Buffer.from([1, 2, 3]))
    })
    assert.deepEqual([...Buffer.from(await (await a.post()).arrayBuffer())], [1, 2, 3])
    const retry = await a.post()
    assert.equal(retry.headers.get('idempotent-replayed'), 'true')
    assert.deepEqual([...Buffer.from(await retry.arrayBuffer())], [1, 2, 3])
    assert.equal(a.count, 1)
  })

  test('an empty payload is saved with its status', async () => {
    const a = await app({}, (_request, reply) => reply.code(202).send())
    assert.equal((await a.post()).status, 202)
    const retry = await a.post()
    assert.equal(retry.status, 202)
    assert.equal(retry.headers.get('idempotent-replayed'), 'true')
    assert.equal(await retry.text(), '')
    assert.equal(a.count, 1)
  })

  test('a hijacked reply saves nothing, so a retry runs the handler again', async () => {
    const a = await app({}, (_request, reply) => {
      reply.hijack()
      reply.raw.writeHead(200, { 'Content-Type': 'text/plain' })
      reply.raw.end('raw')
    })
    assert.equal(await (await a.post()).text(), 'raw')
    assert.equal(await (await a.post()).text(), 'raw')
    assert.equal(a.count, 2)
  })

  test('@fastify/multipart gets the whole file, and a new boundary is a replay', async () => {
    let count = 0
    const fastify = Fastify()
    await fastify.register(idempotency, { store: new MemoryStore() })
    await fastify.register(multipart, { limits: { fileSize: 1_000_000 } })
    fastify.post('/', async (request, reply) => {
      count += 1
      const file = await request.file()
      assert.ok(file)
      const bytes = await file.toBuffer()
      const note = file.fields.note
      reply.code(201)
      return {
        note: note && 'value' in note ? note.value : null,
        size: bytes.byteLength,
        sha256: createHash('sha256').update(bytes).digest('hex'),
      }
    })
    const url = await listen(fastify)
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

  test('a payload from an earlier preParsing hook is read, then given on to the parser', async () => {
    let count = 0
    const fastify = Fastify()
    // A decompression hook, as a plugin can add it.
    fastify.addHook('preParsing', async (request, _reply, payload) =>
      request.headers['content-encoding'] === 'gzip'
        ? Object.assign(payload.pipe(createGunzip()), {
            receivedEncodedLength: Number(request.headers['content-length']),
          })
        : payload,
    )
    await fastify.register(idempotency, { store: new MemoryStore() })
    fastify.post('/', async request => {
      count += 1
      return request.body
    })
    const url = await listen(fastify)
    const send = (body: unknown) =>
      fetch(url, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'Content-Encoding': 'gzip',
          'Idempotency-Key': KEY,
        },
        body: gzipSync(JSON.stringify(body)),
      })
    assert.deepEqual(await (await send({ qty: 1 })).json(), { qty: 1 })
    assert.equal((await send({ qty: 1 })).headers.get('idempotent-replayed'), 'true')
    assert.equal((await send({ qty: 2 })).status, 422)
    assert.equal(count, 1)
  })

  test('with no onEvent, the events go to the Fastify logger', async () => {
    const lines: string[] = []
    const fastify = Fastify({
      logger: { level: 'debug', stream: { write: (line: string) => lines.push(line) } },
    })
    await fastify.register(idempotency, { store: new MemoryStore() })
    fastify.post('/', async () => ({ ok: true }))
    const url = await listen(fastify)
    await fetch(url, { method: 'POST', headers: { 'Idempotency-Key': KEY } })
    const messages = lines.map(line => (JSON.parse(line) as { msg: string }).msg)
    assert.ok(
      messages.some(message => /^\[idempotency\] claimed POST \/ /.test(message)),
      messages.join('\n'),
    )
    assert.ok(
      messages.some(message => /^\[idempotency\] saved POST \/ /.test(message)),
      messages.join('\n'),
    )
  })

  test('a GET passes', async () => {
    const fastify = Fastify()
    await fastify.register(idempotency, { store: new MemoryStore() })
    fastify.get('/', async () => 'ok')
    const url = await listen(fastify)
    assert.equal(await (await fetch(url, { headers: { 'Idempotency-Key': KEY } })).text(), 'ok')
  })

  test('the plugin meta names each major of the peer range, so each major registers the plugin', async () => {
    // Fastify refuses a plugin when its version is not in the `fastify` range of the meta. CI
    // registers the plugin on one major in each lane, so this test compares the two lists.
    const manifest = JSON.parse(
      await readFile(new URL('../package.json', import.meta.url), 'utf8'),
    ) as { peerDependencies: { fastify: string } }
    const majors = [...manifest.peerDependencies.fastify.matchAll(/\^(\d+)\./g)].map(
      ([, major]) => `${major}.x`,
    )
    const meta = (idempotency as unknown as Record<symbol, { fastify: string } | undefined>)[
      Symbol.for('plugin-meta')
    ]
    assert.deepEqual(meta?.fastify.split(' || '), majors)
  })
})
