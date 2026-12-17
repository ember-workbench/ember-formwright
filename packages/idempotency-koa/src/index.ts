import type { IncomingMessage, ServerResponse } from 'node:http'
import { Readable, Stream, Transform, pipeline } from 'node:stream'
import is from '@sindresorhus/is'
import {
  IdempotencyEngine,
  defaultScope,
  readNodeBody,
  userId,
} from '@ember-formwright/idempotency'
import type { EngineOptions, SavedResponse, Ticket } from '@ember-formwright/idempotency'

/** The members of a Koa `Context` that the middleware uses. */
export interface KoaContextLike {
  /** The Node.js request. */
  readonly req: IncomingMessage
  /** The Node.js response. */
  readonly res: ServerResponse
  /** The method. */
  readonly method: string
  /** The URL as received, before a mount changes the path. */
  readonly originalUrl: string
  /** The state. `ctx.state.user` is the user of koa-passport. */
  readonly state: any
  /** The status text, for a response with no body. */
  readonly message: string
  /** The status. */
  status: number
  /** The body. */
  body: unknown
  /** `false` when the handler writes the Node.js response itself. */
  respond?: boolean
  /** Sets a response header. */
  set(field: string, value: string | string[]): void
}

/** The options of {@link idempotency}. */
export interface KoaIdempotencyOptions<
  C extends KoaContextLike = KoaContextLike,
> extends EngineOptions {
  /**
   * The principal of a request, for example `ctx => ctx.session.userId`. With no hook, the
   * principal is the id of `ctx.state.user`. With no principal, the scope is a hash of the
   * `Authorization` header, else `anonymous`.
   */
  readonly scope?: (ctx: C) => string | null | undefined | Promise<string | null | undefined>
}

/** A Koa middleware: the context and `next`. */
export type KoaMiddleware<C extends KoaContextLike = KoaContextLike> = (
  ctx: C,
  next: () => Promise<unknown>,
) => Promise<void>

/** The statuses that Koa sends with no body. */
const EMPTY = new Set([204, 205, 304])

const one = (value: string | readonly string[] | undefined) =>
  Array.isArray(value) ? value.join(', ') : (value as string | undefined)

const report = (error: unknown) => console.error('[idempotency] The store failed.', error)

/** The input of `engine.begin` for one request. */
function beginInput<C extends KoaContextLike>(
  ctx: C,
  engine: IdempotencyEngine,
  scope: (ctx: C) => string | null | undefined | Promise<string | null | undefined>,
) {
  const { req } = ctx
  const query = ctx.originalUrl.indexOf('?')
  const length = one(req.headers['content-length'])
  return {
    method: ctx.method,
    path: query < 0 ? ctx.originalUrl : ctx.originalUrl.slice(0, query),
    target: ctx.originalUrl,
    key: one(req.headers['idempotency-key']),
    contentType: one(req.headers['content-type']),
    contentLength: length === undefined ? null : Number(length),
    scope: async () => defaultScope(await scope(ctx), one(req.headers.authorization)),
    body: () => readNodeBody(req, engine.maxBodyBytes),
  }
}

/**
 * A Koa middleware that runs each POST and PATCH with an `Idempotency-Key` one time. Mount it
 * before the body parser and the routes. It reads the raw body, then gives the same stream to
 * the body parser and the handler. It saves the response that the middlewares after it set.
 *
 * @example
 * ```ts
 * app.use(idempotency({ store: new MemoryStore(), required: ['/payments'] }))
 * app.use(bodyParser())
 * ```
 *
 * @param options - The store and the options. Give the type of your context to read it in
 *   `scope`: `idempotency<Context>({ … })`.
 * @returns The middleware.
 */
export function idempotency<C extends KoaContextLike = KoaContextLike>(
  options: KoaIdempotencyOptions<C>,
): KoaMiddleware<C> {
  const engine = new IdempotencyEngine(options)
  const scope = options.scope ?? ((ctx: C) => userId(ctx.state?.user))
  return async (ctx, next) => {
    const begin = await engine.begin(beginInput(ctx, engine, scope))
    if (begin.action === 'pass') {
      await next()
      return
    }
    if (begin.action === 'respond') {
      respond(ctx, begin.response)
      return
    }
    const { ticket } = begin
    try {
      await next()
    } catch (error) {
      await engine.abort(ticket).catch(report)
      throw error
    }
    await keep(engine, ticket, ctx)
  }
}

function respond(ctx: KoaContextLike, saved: SavedResponse) {
  ctx.status = saved.status
  const grouped = new Map<string, string[]>()
  for (const [name, value] of saved.headers)
    grouped.set(name, [...(grouped.get(name) ?? []), value])
  for (const [name, values] of grouped)
    ctx.set(name, values.length === 1 ? (values[0] as string) : values)
  if (!EMPTY.has(saved.status)) {
    ctx.body = Buffer.from(saved.body.buffer, saved.body.byteOffset, saved.body.byteLength)
  }
}

// The stream check of Koa.
const isStream = (body: unknown): body is Readable => body instanceof Stream || is.nodeStream(body)

/** Saves the response that the middlewares after this one set, as Koa will send it. */
async function keep(engine: IdempotencyEngine, ticket: Ticket, ctx: KoaContextLike) {
  // The handler writes the Node.js response itself, so there is nothing to save.
  if (ctx.respond === false) {
    await engine.abort(ticket).catch(report)
    return
  }
  const status = ctx.status
  const body = await nodeBody(ctx, textBody(ctx, status))
  const finish = (bytes: Uint8Array) =>
    engine.finish(ticket, { status, headers: headersOf(ctx.res), body: bytes }).catch(report)
  if (isStream(body)) {
    const length = ctx.res.getHeader('content-length')
    ctx.body = capture(body, engine.maxResponseBytes, bytes =>
      bytes === null ? engine.abort(ticket).catch(report) : finish(bytes),
    )
    if (length !== undefined) ctx.set('Content-Length', String(length))
    return
  }
  await finish(bytesOf(status, body))
}

/** The body, or for a status with no body the status text that Koa sends. */
function textBody(ctx: KoaContextLike, status: number): unknown {
  const body = ctx.body
  if ((body !== null && body !== undefined) || EMPTY.has(status)) return body
  // Koa sends the status text. The middleware sets it now, so the save has it.
  const text = ctx.req.httpVersionMajor >= 2 ? String(status) : ctx.message || String(status)
  ctx.body = text
  ctx.status = status
  return text
}

/** Changes a Blob or a web stream body into a Buffer or a Node.js stream, as Koa does. */
async function nodeBody(ctx: KoaContextLike, body: unknown): Promise<unknown> {
  let result = body
  if (result instanceof Blob) {
    result = Buffer.from(await result.arrayBuffer())
    ctx.body = result
  }
  if (result instanceof Response) result = result.body
  if (result instanceof ReadableStream) result = Readable.fromWeb(result as never)
  return result
}

/** The bytes that Koa sends for a body that is not a stream. */
function bytesOf(status: number, body: unknown): Uint8Array {
  if (EMPTY.has(status) || body === null || body === undefined) return new Uint8Array(0)
  if (is.buffer(body)) return body
  if (is.string(body)) return Buffer.from(body)
  // Koa sends each other body as JSON.
  return Buffer.from(JSON.stringify(body) ?? '')
}

function headersOf(res: ServerResponse): Array<[string, string]> {
  const headers: Array<[string, string]> = []
  for (const [name, value] of Object.entries(res.getHeaders())) {
    if (value === undefined) continue
    for (const one of Array.isArray(value) ? value : [value]) headers.push([name, String(one)])
  }
  return headers
}

/**
 * A stream that gives each chunk of `source` and keeps up to `limit` + 1 bytes. At the end it
 * waits for `done` with the bytes, so the record is complete before the response ends. An
 * error of `source` calls `done` with `null`.
 */
function capture(
  source: Readable,
  limit: number,
  done: (bytes: Uint8Array | null) => Promise<unknown>,
): Readable {
  const chunks: Buffer[] = []
  let size = 0
  let called = false
  const call = (bytes: Uint8Array | null) => {
    if (called) return Promise.resolve()
    called = true
    return done(bytes)
  }
  const pass = new Transform({
    transform(chunk: Buffer, _encoding, callback) {
      if (size <= limit) chunks.push(Buffer.from(chunk.subarray(0, limit + 1 - size)))
      size += chunk.byteLength
      callback(null, chunk)
    },
    flush(callback) {
      void call(Buffer.concat(chunks)).then(() => callback())
    },
  })
  source.once('error', () => void call(null))
  pipeline(source, pass, () => undefined)
  return pass
}

export { MemoryStore } from '@ember-formwright/idempotency'
export type { IdempotencyStore } from '@ember-formwright/idempotency'
