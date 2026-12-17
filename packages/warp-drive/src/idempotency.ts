import { IdempotencyError, idempotencyHeaders, type SaveContext } from '@ember-formwright/ember'

/** Each problem type of the protocol is a section of this guide page. */
const PROBLEM_PAGE = 'idempotency.md#'
/** The retries of a 409 `in-progress` after the first try. */
const RETRIES = 3
/** The operations that carry the key of a form. A delete has no body to protect. */
const SAVES = new Set(['createRecord', 'updateRecord'])
const HEADER = 'Idempotency-Key'

/**
 * The options that `warpDriveAdapter` gives to `record.save()`. A type, not an interface, so
 * it matches the `Record<string, unknown>` options of `Model.save()`.
 */
export type IdempotencySaveOptions = {
  adapterOptions: { readonly idempotencyKey: string }
}

/**
 * The save options of a form save: `record.save({ adapterOptions: { idempotencyKey } })`.
 * The key is a getter, so the form makes a key only when a handler or an adapter reads it.
 */
export const saveOptions = (context: SaveContext): IdempotencySaveOptions => ({
  adapterOptions: {
    get idempotencyKey() {
      return context.idempotencyKey
    },
  },
})

/** The parts of a response that can be a problem of the protocol. */
interface Reply {
  status: unknown
  body: unknown
  retryAfter: unknown
}

/** An error for a response body that is a problem of the protocol, else `undefined`. */
function problemOf({ status, body, retryAfter }: Reply): IdempotencyError | undefined {
  const { type, title } = (body ?? {}) as { type?: unknown; title?: string }
  return Number(status) >= 400 && String(type).includes(PROBLEM_PAGE)
    ? new IdempotencyError(String(type), Number(status), title, Number(retryAfter) || undefined)
    : undefined
}

/**
 * The wait in milliseconds before the next try. Throws the problem, or the error that is not
 * a problem, when no try is left.
 */
function waitBeforeRetry(error: unknown, problem: unknown, retries: number): number {
  if (!(problem instanceof IdempotencyError)) throw error
  if (problem.status !== 409 || retries === RETRIES) throw problem
  return (problem.retryAfter ?? 1) * 1000
}

/**
 * Sends, and sends again after `Retry-After` while the server answers 409 `in-progress`, 3
 * times at most. A problem of the protocol leaves as an `IdempotencyError`.
 */
async function withRetries<T>(
  send: () => Promise<T>,
  read: (error: unknown) => unknown,
): Promise<T> {
  for (let retries = 0; ; retries++) {
    try {
      return await send()
    } catch (error) {
      const wait = waitBeforeRetry(error, read(error) ?? error, retries)
      await new Promise(resolve => setTimeout(resolve, wait))
    }
  }
}

/** The parts of a WarpDrive request that `idempotencyHandler` reads. */
export interface KeyedRequest {
  /** The operation: `createRecord` and `updateRecord` carry the key of a form save. */
  op?: string
  /** The headers. A request with its own `Idempotency-Key` keeps it. */
  headers?: Headers
  /** The data of a `record.save()` request, with the save options. */
  data?: { options?: { adapterOptions?: { idempotencyKey?: unknown } } }
}

/** The parts of a WarpDrive request error (the `Fetch` handler) that the handler reads. */
interface RequestError {
  status?: number
  content?: unknown
  response?: { headers?: Headers }
}

/**
 * A WarpDrive request handler for the Idempotency Protocol. Put it before `Fetch`:
 * `useLegacyStore({ handlers: [idempotencyHandler] })` or `manager.use([idempotencyHandler, Fetch])`.
 *
 * - It adds the `Idempotency-Key` header to a create or an update that has the key in
 *   `data.options.adapterOptions.idempotencyKey`: the options of `record.save()` that
 *   `warpDriveAdapter` gives.
 * - For a request with the key (its own header, or the save options), it retries a 409
 *   `in-progress` after `Retry-After`, 3 times at most, and it throws each problem of the
 *   protocol as an `IdempotencyError`. A 422 `key-reused` then shows its message in the form.
 * - It sends any other request on with no change.
 *
 * A legacy adapter (`RESTAdapter`, `JSONAPIAdapter`) sends its own requests, so no handler
 * sees them. Use `idempotentAdapter` for it.
 */
export const idempotencyHandler = {
  /**
   * Sends the request on, with the key, its retries and its problems.
   *
   * @param context - The request context of WarpDrive.
   * @param next - The next handler.
   * @returns The response of the next handler.
   */
  request<T>(
    context: { request: KeyedRequest },
    next: (request: KeyedRequest) => Promise<T>,
  ): Promise<T> {
    const { request } = context
    const key = SAVES.has(request.op!)
      ? request.data?.options?.adapterOptions?.idempotencyKey
      : undefined
    if (!key && !request.headers?.has(HEADER)) return next(request)
    const headers = new Headers(request.headers)
    if (key) headers.set(HEADER, idempotencyHeaders(String(key))[HEADER]!)
    return withRetries(
      () => next({ ...request, headers }),
      error => {
        const { status, content, response } = (error ?? {}) as RequestError
        return problemOf({
          status,
          body: content,
          retryAfter: response?.headers?.get('retry-after'),
        })
      },
    )
  },
}

/** The parts of a legacy WarpDrive or ember-data adapter that `idempotentAdapter` changes. */
export interface LegacyAdapter {
  /** Saves a new record. The mixin adds the key of its snapshot. */
  createRecord(store: never, type: never, snapshot: never): Promise<unknown>
  /** Saves a changed record. The mixin adds the key of its snapshot. */
  updateRecord(store: never, type: never, snapshot: never): Promise<unknown>
  /** Builds the options of a request. The mixin adds the header here. */
  ajaxOptions(url: string, method: string, options?: { headers?: Record<string, string> }): object
  /** Turns a response into a payload or an error. The mixin reads the problems here. */
  handleResponse(
    status: number,
    headers: Record<string, string>,
    payload: unknown,
    requestData: never,
  ): unknown
}

/** The key of the save that is building its request, for each adapter. */
const building = new WeakMap<object, string>()

/** Runs a save of a legacy adapter with the key of its snapshot, and its retries. */
function sendKeyed({
  adapter,
  snapshot,
  save,
}: {
  adapter: object
  snapshot: { adapterOptions?: { idempotencyKey?: unknown } }
  save: () => Promise<unknown>
}): Promise<unknown> {
  return withRetries(
    () => {
      const key = snapshot.adapterOptions?.idempotencyKey
      if (key) building.set(adapter, String(key))
      try {
        return save()
      } finally {
        building.delete(adapter)
      }
    },
    () => undefined,
  )
}

/**
 * Makes a legacy adapter send the key of a form save:
 * `export default class ApplicationAdapter extends idempotentAdapter(JSONAPIAdapter) {}`.
 *
 * - `createRecord` and `updateRecord` add the `Idempotency-Key` header when the snapshot
 *   has `adapterOptions.idempotencyKey`, the options that `warpDriveAdapter` gives.
 * - A problem of the protocol becomes an `IdempotencyError`. A 409 `in-progress` is sent
 *   again after `Retry-After`, 3 times at most.
 *
 * The adapter must build its request in `createRecord` or `updateRecord` before its first
 * `await`, as the adapters of WarpDrive and ember-data do: `ajaxOptions` reads the key then.
 */
// A mixin class must take `any[]` in its constructor (TypeScript error 2545).
export function idempotentAdapter<B extends abstract new (...args: any[]) => LegacyAdapter>(
  Base: B,
): B {
  abstract class IdempotentAdapter extends Base {
    override createRecord(store: never, type: never, snapshot: never) {
      return sendKeyed({
        adapter: this,
        snapshot,
        save: () => super.createRecord(store, type, snapshot),
      })
    }

    override updateRecord(store: never, type: never, snapshot: never) {
      return sendKeyed({
        adapter: this,
        snapshot,
        save: () => super.updateRecord(store, type, snapshot),
      })
    }

    override ajaxOptions(
      url: string,
      method: string,
      options: { headers?: Record<string, string> } = {},
    ) {
      const key = building.get(this)
      return super.ajaxOptions(
        url,
        method,
        key ? { ...options, headers: { ...options.headers, ...idempotencyHeaders(key) } } : options,
      )
    }

    override handleResponse(
      status: number,
      headers: Record<string, string>,
      payload: unknown,
      requestData: never,
    ) {
      return (
        problemOf({ status, body: payload, retryAfter: headers['retry-after'] }) ??
        super.handleResponse(status, headers, payload, requestData)
      )
    }
  }
  return IdempotentAdapter as unknown as B
}
