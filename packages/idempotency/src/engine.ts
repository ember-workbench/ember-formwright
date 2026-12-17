import { fingerprint } from './fingerprint.ts'
import { parseKey } from './key.ts'
import { problemResponse } from './problems.ts'
import type { ProblemName } from './problems.ts'
import {
  DEFAULTS,
  REPLAYED_HEADER,
  fitsResponseLimit,
  saveDecision,
  savedHeaders,
} from './response.ts'
import { storeKey } from './scope.ts'
import type { IdempotencyStore, SavedResponse } from './store.ts'

/** The name of an {@link IdempotencyEvent}. */
export type IdempotencyEventType =
  | 'claimed'
  | 'saved'
  | 'released'
  | 'replayed'
  | 'in-progress'
  | 'key-reused'
  | 'missing-key'
  | 'invalid-key'
  | 'too-large'
  | 'anonymous-scope'

/** What the middleware did with one request. `onEvent` gets it. */
export interface IdempotencyEvent {
  /** What happened. */
  readonly type: IdempotencyEventType
  /** The request method. */
  readonly method: string
  /** The request path. */
  readonly path: string
  /** The hashed store key, when the request had a valid key and a body under the limit. */
  readonly storeKey?: string
  /** The time from the start of the request in the middleware, in milliseconds. */
  readonly duration: number
}

/** The options that each TypeScript middleware shares. Each time is in milliseconds. */
export interface EngineOptions {
  /** The place that keeps the records. */
  readonly store: IdempotencyStore
  /** The methods to protect. The default is `POST` and `PATCH`. */
  readonly methods?: readonly string[]
  /**
   * Refuse a request with no key: `true` for each route, a list of paths, or a function. The
   * default is `false`.
   */
  readonly required?: boolean | readonly string[] | ((path: string, method: string) => boolean)
  /** How long a completed record stays. The default is 24 hours. */
  readonly ttl?: number
  /** How long an in-flight record stays. The default is 60 seconds. */
  readonly lockTimeout?: number
  /** Save a 5xx response too. The default is `false`. */
  readonly saveServerErrors?: boolean
  /** A bigger request body passes with no protection. The default is 10 MiB. */
  readonly maxBodyBytes?: number
  /** A bigger response is replayed with an empty body. The default is 1 MiB. */
  readonly maxResponseBytes?: number
  /** More response headers to keep. */
  readonly saveHeaders?: readonly string[]
  /**
   * Gets each event. The default writes a warning for `too-large` and `anonymous-scope`, and
   * nothing for the other events.
   */
  readonly onEvent?: (event: IdempotencyEvent) => void
}

/** One request, as an adapter gives it to the engine. */
export interface EngineRequest {
  /** The request method. */
  readonly method: string
  /** The path as received, with no query string. */
  readonly path: string
  /** The path and the query string as received. */
  readonly target: string
  /** The value of the `Idempotency-Key` header, or `null`. */
  readonly key: string | null | undefined
  /** The value of the `Content-Type` header. */
  readonly contentType?: string | null | undefined
  /** The value of the `Content-Length` header, when the adapter knows it. */
  readonly contentLength?: number | null | undefined
  /** The scope of the request. The engine calls it only for a protected request. */
  readonly scope: () => string | Promise<string>
  /** The body. The engine calls it only for a protected request, and one time. */
  readonly body: () => Uint8Array | Promise<Uint8Array>
  /**
   * `true` when the route requires a key, whatever the `required` option says. An adapter sets
   * it from the route, for example from the `@Idempotent()` decorator of NestJS.
   */
  readonly required?: boolean | undefined
}

/** A claimed request. Give it to {@link IdempotencyEngine.finish} or {@link IdempotencyEngine.abort}. */
export interface Ticket {
  /** The hashed key of the record. */
  readonly storeKey: string
  /** The token of the claim. */
  readonly token: string
  /** The request method. */
  readonly method: string
  /** The request path. */
  readonly path: string
  /** When the engine got the request, from `performance.now()`. */
  readonly started: number
}

/** The result of {@link IdempotencyEngine.begin}. */
export type Begin =
  /** Run the handler with no protection. */
  | { readonly action: 'pass' }
  /** Write this response, and do not run the handler: a replay or a problem. */
  | { readonly action: 'respond'; readonly response: SavedResponse }
  /** Run the handler, then call `finish` with its response, or `abort` on an exception. */
  | { readonly action: 'proceed'; readonly ticket: Ticket }

const WARNINGS: Partial<Record<IdempotencyEventType, string>> = {
  'too-large': 'the body is over maxBodyBytes, so the request has no protection.',
  'anonymous-scope':
    'a required route has the anonymous scope, so all anonymous clients share its keys. Set the scope option.',
}

const warning = (event: IdempotencyEvent) => {
  const text = WARNINGS[event.type]
  return text && `[idempotency] ${event.method} ${event.path}: ${text}`
}

const warn = (event: IdempotencyEvent) => {
  const line = warning(event)
  if (line) console.warn(line)
}

/** The two calls of a framework logger that {@link logEvents} uses. */
export interface EventLogger {
  /** Writes a debug line. */
  debug(line: string): void
  /** Writes a warning. */
  warn(line: string): void
}

/**
 * The default `onEvent` of a middleware whose framework has a logger (FR-9 of the protocol
 * page): one debug line for each event, and a warning for `too-large` and `anonymous-scope`.
 *
 * @example
 * ```ts
 * new IdempotencyEngine({ store, onEvent: logEvents(fastify.log) })
 * ```
 *
 * @param logger - The logger of the framework.
 * @returns The `onEvent` function.
 */
export function logEvents(logger: EventLogger): (event: IdempotencyEvent) => void {
  return event => {
    const line = warning(event)
    if (line) {
      logger.warn(line)
      return
    }
    const key = event.storeKey === undefined ? '' : ` ${event.storeKey}`
    logger.debug(
      `[idempotency] ${event.type} ${event.method} ${event.path}${key} (${event.duration.toFixed(2)} ms)`,
    )
  }
}

type RequiredOption = NonNullable<EngineOptions['required']>

function requiredCheck(required: RequiredOption): (path: string, method: string) => boolean {
  if (required === true || required === false) return () => required
  if (Array.isArray(required)) return path => required.includes(path)
  return required as (path: string, method: string) => boolean
}

function limitsOf(options: EngineOptions) {
  return {
    ttl: options.ttl ?? DEFAULTS.ttl,
    lockTimeout: options.lockTimeout ?? DEFAULTS.lockTimeout,
    maxBodyBytes: options.maxBodyBytes ?? DEFAULTS.maxBodyBytes,
    maxResponseBytes: options.maxResponseBytes ?? DEFAULTS.maxResponseBytes,
  }
}

/** The helpers of `begin`: the request, and the functions that report an event or a problem. */
interface Screen {
  readonly request: EngineRequest
  readonly method: string
  readonly required: () => boolean
  readonly emit: (type: IdempotencyEventType, key?: string) => void
  readonly problem: (name: ProblemName, key?: string) => Begin
}

/**
 * The protocol in one class, with no framework. An adapter calls `begin` before the handler,
 * then `finish` or `abort`. Each TypeScript middleware is such an adapter.
 */
export class IdempotencyEngine {
  readonly #store: IdempotencyStore
  readonly #methods: ReadonlySet<string>
  readonly #required: (path: string, method: string) => boolean
  readonly #ttl: number
  readonly #lockTimeout: number
  readonly #saveServerErrors: boolean
  readonly #maxBodyBytes: number
  readonly #maxResponseBytes: number
  readonly #saveHeaders: readonly string[]
  readonly #onEvent: (event: IdempotencyEvent) => void
  #anonymousReported = false

  /** @param options - The store and the options. */
  constructor(options: EngineOptions) {
    this.#store = options.store
    this.#methods = new Set((options.methods ?? DEFAULTS.methods).map(m => m.toUpperCase()))
    this.#required = requiredCheck(options.required ?? false)
    const limits = limitsOf(options)
    this.#ttl = limits.ttl
    this.#lockTimeout = limits.lockTimeout
    this.#maxBodyBytes = limits.maxBodyBytes
    this.#maxResponseBytes = limits.maxResponseBytes
    this.#saveServerErrors = options.saveServerErrors ?? false
    this.#saveHeaders = options.saveHeaders ?? []
    this.#onEvent = options.onEvent ?? warn
  }

  /** The limit of a request body. A bigger body passes with no protection. */
  get maxBodyBytes(): number {
    return this.#maxBodyBytes
  }

  /** The limit of a saved response body. An adapter keeps at most one byte more than it. */
  get maxResponseBytes(): number {
    return this.#maxResponseBytes
  }

  /**
   * Whether the engine protects a method. An adapter can skip work for the other methods.
   *
   * @param method - The request method, in any case.
   * @returns `true` for a method of the `methods` option.
   */
  protects(method: string): boolean {
    return this.#methods.has(method.toUpperCase())
  }

  /**
   * Decides what happens to a request before the handler.
   *
   * @param request - The request, from the adapter.
   * @returns `pass`, `respond` with a response, or `proceed` with a ticket.
   */
  async begin(request: EngineRequest): Promise<Begin> {
    const started = performance.now()
    const method = request.method.toUpperCase()
    const { path } = request
    const emit = (type: IdempotencyEventType, key?: string) =>
      this.#onEvent({
        type,
        method,
        path,
        ...(key === undefined ? {} : { storeKey: key }),
        duration: performance.now() - started,
      })
    const problem = (name: ProblemName, key?: string): Begin => {
      emit(name, key)
      return { action: 'respond', response: problemResponse(name) }
    }
    const required = () => request.required === true || this.#required(path, method)

    const screened = await this.#screen({ request, method, required, emit, problem })
    if ('action' in screened) return screened
    const { parsedKey, body } = screened

    const scope = await request.scope()
    const key = await storeKey(scope, method, path, parsedKey)
    if (scope === 'anonymous' && !this.#anonymousReported && required()) {
      this.#anonymousReported = true
      emit('anonymous-scope', key)
    }
    const print = await fingerprint({
      method,
      target: request.target,
      contentType: request.contentType,
      body,
    })
    const claim = await this.#store.claim(key, print, this.#lockTimeout)
    if (claim.outcome === 'claimed') {
      emit('claimed', key)
      return {
        action: 'proceed',
        ticket: { storeKey: key, token: claim.token, method, path, started },
      }
    }
    if (claim.fingerprint !== print) return problem('key-reused', key)
    if (claim.outcome === 'in-flight') return problem('in-progress', key)
    emit('replayed', key)
    return { action: 'respond', response: this.replay(claim.response) }
  }

  /**
   * Saves or releases the record after the handler, by the status of its response.
   *
   * @param ticket - The ticket from `begin`.
   * @param response - The status, the headers and the full body of the handler response.
   */
  async finish(ticket: Ticket, response: SavedResponse): Promise<void> {
    if (saveDecision(response.status, this.#saveServerErrors) === 'release') {
      await this.abort(ticket)
      return
    }
    const body = fitsResponseLimit(response.body.byteLength, this.#maxResponseBytes)
      ? response.body
      : new Uint8Array(0)
    await this.#store.complete(
      ticket.storeKey,
      ticket.token,
      { status: response.status, headers: savedHeaders(response.headers, this.#saveHeaders), body },
      this.#ttl,
    )
    this.#emit('saved', ticket)
  }

  /**
   * Releases the record after an exception in the handler, so that a retry runs it again.
   *
   * @param ticket - The ticket from `begin`.
   */
  async abort(ticket: Ticket): Promise<void> {
    await this.#store.release(ticket.storeKey, ticket.token)
    this.#emit('released', ticket)
  }

  /**
   * A saved response with the replay header.
   *
   * @param saved - The response from the store.
   * @returns The response to write.
   */
  replay(saved: SavedResponse): SavedResponse {
    return {
      ...saved,
      headers: [...saved.headers, [REPLAYED_HEADER[0].toLowerCase(), REPLAYED_HEADER[1]]],
    }
  }

  async #screen(screen: Screen): Promise<Begin | { parsedKey: string; body: Uint8Array }> {
    const { request, method, required, emit, problem } = screen
    if (!this.#methods.has(method)) return { action: 'pass' }
    const parsed = parseKey(request.key)
    if (parsed.result === 'missing') {
      return required() ? problem('missing-key') : { action: 'pass' }
    }
    if (parsed.result === 'invalid') return problem('invalid-key')

    if ((request.contentLength ?? 0) > this.#maxBodyBytes) {
      emit('too-large')
      return { action: 'pass' }
    }
    const body = await request.body()
    if (body.byteLength > this.#maxBodyBytes) {
      emit('too-large')
      return { action: 'pass' }
    }
    return { parsedKey: parsed.key, body }
  }

  #emit(type: IdempotencyEventType, ticket: Ticket) {
    this.#onEvent({
      type,
      method: ticket.method,
      path: ticket.path,
      storeKey: ticket.storeKey,
      duration: performance.now() - ticket.started,
    })
  }
}
