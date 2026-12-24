import type { IncomingMessage, ServerResponse } from 'node:http'
import { Logger, Module, SetMetadata, StreamableFile } from '@nestjs/common'
import type {
  CallHandler,
  CustomDecorator,
  DynamicModule,
  ExecutionContext,
  NestInterceptor,
} from '@nestjs/common'
import { RESPONSE_PASSTHROUGH_METADATA, ROUTE_ARGS_METADATA } from '@nestjs/common/constants.js'
import { RouteParamtypes } from '@nestjs/common/enums/route-paramtypes.enum.js'
import { APP_INTERCEPTOR, Reflector } from '@nestjs/core'
import { catchError, from, mergeMap, of, throwError } from 'rxjs'
import type { Observable } from 'rxjs'
import {
  IdempotencyEngine,
  captureNodeResponse,
  defaultScope,
  hasNodeBody,
  logEvents,
  readNodeBody,
  userId,
  writeNodeResponse,
} from '@ember-formwright/idempotency'
import type { EngineOptions, SavedResponse } from '@ember-formwright/idempotency'

/** The members of the request of the Express platform that the interceptor uses. */
export interface NestRequestLike extends IncomingMessage {
  /** The URL as received, before a mount changes the path. */
  readonly originalUrl?: string
  /** The user that a guard sets, for example the guard of Passport. */
  readonly user?: unknown
  /** The raw body. Nest keeps it when you create the app with `rawBody: true`. */
  readonly rawBody?: Buffer
}

/** The options of {@link IdempotencyModule.forRoot}. */
export interface NestIdempotencyOptions<
  Req extends NestRequestLike = NestRequestLike,
> extends EngineOptions {
  /**
   * The principal of a request, for example `req => req.session.userId`. With no hook, the
   * principal is the id of `req.user`. With no principal, the scope is a hash of the
   * `Authorization` header, else `anonymous`.
   */
  readonly scope?: (req: Req) => string | null | undefined | Promise<string | null | undefined>
}

/** The metadata key of {@link Idempotent}. */
export const IDEMPOTENT_METADATA = 'formwright:idempotent'

const RAW_BODY =
  '[idempotency] The body parser read the request body before the interceptor. Create the app with rawBody: true, for example NestFactory.create(AppModule, { rawBody: true }). Nest keeps the raw body of JSON and form bodies only.'

const one = (value: string | readonly string[] | undefined) =>
  Array.isArray(value) ? value.join(', ') : (value as string | undefined)

/** The fields of the engine input that come from the request line and the headers. */
function describeRequest(req: NestRequestLike) {
  const target = req.originalUrl ?? req.url ?? '/'
  const query = target.indexOf('?')
  const length = one(req.headers['content-length'])
  return {
    method: req.method ?? 'GET',
    path: query < 0 ? target : target.slice(0, query),
    target,
    key: one(req.headers['idempotency-key']),
    contentType: one(req.headers['content-type']),
    contentLength: length === undefined ? null : Number(length),
  }
}

async function readBody(
  req: NestRequestLike,
  stream: IncomingMessage,
  limit: number,
): Promise<Uint8Array> {
  if (req.rawBody instanceof Uint8Array) return req.rawBody
  if (stream.readableEnded && hasNodeBody(req.headers)) throw new Error(RAW_BODY)
  return readNodeBody(stream, limit)
}

/**
 * Requires an `Idempotency-Key` on a route, or on each route of a controller. A request with
 * no key gets 400. Use it as `@Idempotent()` above the method or the class.
 *
 * @returns The decorator.
 */
export function Idempotent(): CustomDecorator<string> {
  return SetMetadata(IDEMPOTENT_METADATA, true)
}

/**
 * The interceptor that runs each POST and PATCH with an `Idempotency-Key` one time.
 * {@link IdempotencyModule.forRoot} adds it to each route. Give it to `@UseInterceptors()` to
 * protect one controller only.
 */
export class IdempotencyInterceptor implements NestInterceptor {
  readonly #engine: IdempotencyEngine
  readonly #scope: (
    req: NestRequestLike,
  ) => string | null | undefined | Promise<string | null | undefined>
  readonly #reflector: Reflector
  readonly #logger = new Logger('Idempotency')

  /**
   * @param options - The store and the options.
   * @param reflector - The reflector of the app, to read {@link Idempotent}.
   */
  constructor(options: NestIdempotencyOptions<any>, reflector: Reflector = new Reflector()) {
    this.#engine = new IdempotencyEngine({
      ...options,
      onEvent: options.onEvent ?? logEvents(this.#logger),
    })
    this.#scope = options.scope ?? ((req: NestRequestLike) => userId(req.user))
    this.#reflector = reflector
  }

  #isRequired(context: ExecutionContext): boolean {
    const required = this.#reflector.getAllAndOverride<boolean | undefined>(IDEMPOTENT_METADATA, [
      context.getHandler(),
      context.getClass(),
    ])
    return required === true
  }

  /**
   * Claims the key before the handler, or sends the saved response. Saves the response of the
   * handler. An exception of the handler releases the key.
   *
   * @param context - The context of the request.
   * @param next - The handler.
   * @returns The response of the handler, or the saved response.
   */
  async intercept(context: ExecutionContext, next: CallHandler): Promise<Observable<unknown>> {
    if (context.getType() !== 'http') return next.handle()
    const http = context.switchToHttp()
    const req = http.getRequest<NestRequestLike & { readonly raw?: IncomingMessage }>()
    const reply = http.getResponse<ServerResponse & { readonly raw?: ServerResponse }>()
    // The Fastify platform gives its own request and reply, with the Node.js objects in `raw`.
    const stream = req.raw ?? req
    const res = reply.raw ?? reply
    const engine = this.#engine
    const begin = await engine.begin({
      ...describeRequest(req),
      required: this.#isRequired(context),
      scope: async () => defaultScope(await this.#scope(req), one(req.headers.authorization)),
      body: async () => readBody(req, stream, engine.maxBodyBytes),
    })
    if (begin.action === 'pass') return next.handle()
    if (begin.action === 'respond') {
      if (!handlesResponse(context)) return of(replay(res, begin.response))
      // Nest does not send a value for a handler with @Res(), so the interceptor writes it.
      writeNodeResponse(res, begin.response)
      return of(undefined)
    }
    const { ticket } = begin
    const report = (error: unknown) => this.#logger.error('[idempotency] The store failed.', error)
    const stop = captureNodeResponse(res, {
      limit: engine.maxResponseBytes,
      save: saved => engine.finish(ticket, saved),
      onError: report,
    })
    return next.handle().pipe(
      catchError((error: unknown) => {
        // The exception filter writes the error response. It is not saved.
        stop()
        return from(engine.abort(ticket).catch(report)).pipe(
          mergeMap(() => throwError(() => error)),
        )
      }),
    )
  }
}

// reflect-metadata, which Nest loads, adds getMetadata to Reflect.
const getMetadata = (key: string, target: object, property: string): unknown =>
  (Reflect as unknown as { getMetadata(...args: [string, object, string]): unknown }).getMetadata(
    key,
    target,
    property,
  )

/**
 * `true` when the handler writes the response itself, with `@Res()` or `@Next()` and no
 * `passthrough`. Nest makes the same decision from the same metadata.
 */
function handlesResponse(context: ExecutionContext): boolean {
  const host = context.getClass()
  const name = context.getHandler().name
  const args = (getMetadata(ROUTE_ARGS_METADATA, host, name) ?? {}) as Record<string, unknown>
  const writes = Object.keys(args).some(key => {
    const type = Number(key.split(':')[0])
    return type === RouteParamtypes.RESPONSE || type === RouteParamtypes.NEXT
  })
  return writes && getMetadata(RESPONSE_PASSTHROUGH_METADATA, host, name) !== true
}

/** The statuses that have no body. */
const EMPTY = new Set([204, 205, 304])

function setSavedHeaders(res: ServerResponse, headers: SavedResponse['headers']): void {
  const grouped = new Map<string, string[]>()
  for (const [name, value] of headers) grouped.set(name, [...(grouped.get(name) ?? []), value])
  for (const [name, values] of grouped)
    res.setHeader(name, values.length === 1 ? (values[0] as string) : values)
}

/**
 * Sets the saved status and headers on the Node.js response, and gives the body to Nest. The
 * interceptor does not use `res.set` of Express, because it adds a charset to `Content-Type`.
 */
function replay(res: ServerResponse, saved: SavedResponse): StreamableFile | undefined {
  res.statusCode = saved.status
  setSavedHeaders(res, saved.headers)
  const { body } = saved
  if (EMPTY.has(saved.status) || body.byteLength === 0) return undefined
  return new StreamableFile(Buffer.from(body.buffer, body.byteOffset, body.byteLength))
}

/**
 * The module that adds {@link IdempotencyInterceptor} to each route of the app. Create the app
 * with `rawBody: true`, so that the interceptor gets the raw bytes of a parsed body.
 *
 * @example
 * ```ts
 * @Module({ imports: [IdempotencyModule.forRoot({ store: new MemoryStore() })] })
 * export class AppModule {}
 *
 * const app = await NestFactory.create(AppModule, { rawBody: true })
 * ```
 */
export class IdempotencyModule {
  /**
   * The module with the store and the options.
   *
   * @param options - The store and the options.
   * @returns The module, for `imports`.
   */
  static forRoot<Req extends NestRequestLike = NestRequestLike>(
    options: NestIdempotencyOptions<Req>,
  ): DynamicModule {
    return {
      module: IdempotencyModule,
      providers: [
        {
          provide: APP_INTERCEPTOR,
          useFactory: (reflector: Reflector) => new IdempotencyInterceptor(options, reflector),
          inject: [Reflector],
        },
      ],
    }
  }
}
// Node.js strips types but does not run decorator syntax, so the package calls the decorator.
Module({})(IdempotencyModule)

export { MemoryStore } from '@ember-formwright/idempotency'
export type { IdempotencyStore } from '@ember-formwright/idempotency'
