import type { IncomingMessage, ServerResponse } from 'node:http'
import {
  IdempotencyEngine,
  captureNodeResponse,
  defaultScope,
  readNodeBody,
  userId,
  writeNodeResponse,
} from '@ember-formwright/idempotency'
import type { Begin, EngineOptions } from '@ember-formwright/idempotency'

/** The members of an Express request that the middleware reads. */
export interface ExpressRequestLike extends IncomingMessage {
  /** The URL as received, before a mount path changes `url`. */
  originalUrl?: string
  /** The user that Passport or another auth middleware sets. */
  user?: unknown
  /** The raw body, when a `verify` hook of a body parser before the middleware keeps it. */
  rawBody?: unknown
}

/** The options of {@link idempotency}. */
export interface ExpressIdempotencyOptions<
  Req extends ExpressRequestLike = ExpressRequestLike,
> extends EngineOptions {
  /**
   * The principal of a request, for example `req => req.session.userId`. With no hook, the
   * principal is the id of `req.user`. With no principal, the scope is a hash of the
   * `Authorization` header, else `anonymous`.
   */
  readonly scope?: (req: Req) => string | null | undefined | Promise<string | null | undefined>
}

/** An Express middleware: the request, the response and `next`. */
export type ExpressMiddleware<Req extends ExpressRequestLike = ExpressRequestLike> = (
  req: Req,
  res: ServerResponse,
  next: (error?: unknown) => void,
) => void

const one = (value: string | readonly string[] | undefined) =>
  Array.isArray(value) ? value.join(', ') : (value as string | undefined)

/**
 * An Express middleware that runs each POST and PATCH with an `Idempotency-Key` one time.
 * Mount it before the body parsers and the routes. It reads the raw body, then gives the same
 * stream to `express.json()`, multer and the handler.
 *
 * @example
 * ```ts
 * app.use(idempotency({ store: new MemoryStore(), required: ['/payments'] }))
 * app.use(express.json())
 * ```
 *
 * @param options - The store and the options. Give the type of your request to read it in
 *   `scope`: `idempotency<Request>({ … })`.
 * @returns The middleware.
 */
export function idempotency<Req extends ExpressRequestLike = ExpressRequestLike>(
  options: ExpressIdempotencyOptions<Req>,
): ExpressMiddleware<Req> {
  const engine = new IdempotencyEngine(options)
  const scope = options.scope ?? ((req: Req) => userId(req.user))
  return (req, res, next) => {
    void run({ engine, scope, req, res, next })
  }
}

type Scope<Req> = (req: Req) => string | null | undefined | Promise<string | null | undefined>

interface RunContext<Req extends ExpressRequestLike> {
  readonly engine: IdempotencyEngine
  readonly scope: Scope<Req>
  readonly req: Req
  readonly res: ServerResponse
  readonly next: (error?: unknown) => void
}

function splitTarget(req: ExpressRequestLike): { target: string; path: string } {
  const target = req.originalUrl ?? req.url ?? '/'
  const query = target.indexOf('?')
  return { target, path: query < 0 ? target : target.slice(0, query) }
}

function contentLengthOf(req: ExpressRequestLike): number | null {
  const length = one(req.headers['content-length'])
  return length === undefined ? null : Number(length)
}

function beginInput<Req extends ExpressRequestLike>({ engine, scope, req }: RunContext<Req>) {
  const { target, path } = splitTarget(req)
  return {
    method: req.method ?? 'GET',
    path,
    target,
    key: one(req.headers['idempotency-key']),
    contentType: one(req.headers['content-type']),
    contentLength: contentLengthOf(req),
    scope: async () => defaultScope(await scope(req), one(req.headers.authorization)),
    body: () =>
      req.rawBody instanceof Uint8Array ? req.rawBody : readNodeBody(req, engine.maxBodyBytes),
  }
}

async function run<Req extends ExpressRequestLike>(context: RunContext<Req>): Promise<void> {
  const { engine, res, next } = context
  let begin: Begin
  try {
    begin = await engine.begin(beginInput(context))
  } catch (error) {
    next(error)
    return
  }
  if (begin.action === 'pass') return next()
  if (begin.action === 'respond') return writeNodeResponse(res, begin.response)
  const { ticket } = begin
  // An exception of the handler reaches the error handler of Express, and its response comes
  // here: a 5xx releases the record.
  captureNodeResponse(res, {
    limit: engine.maxResponseBytes,
    save: saved => engine.finish(ticket, saved),
    onError: error => console.error('[idempotency] The save failed.', error),
  })
  next()
}

export { MemoryStore } from '@ember-formwright/idempotency'
export type { IdempotencyStore } from '@ember-formwright/idempotency'
