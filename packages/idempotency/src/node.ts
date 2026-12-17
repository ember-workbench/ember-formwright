// The Node.js part of the Express, Koa, Fastify and NestJS middlewares: read the raw body and
// put it back, capture the response for the save, and write a saved response. The functions
// use only members of `IncomingMessage` and `ServerResponse`, and import nothing from Node.js.
import { concat, utf8 } from './hash.ts'
import type { SavedResponse } from './store.ts'

/** The members of a Node.js `IncomingMessage` that {@link readNodeBody} uses. */
export interface NodeRequestStream {
  /** The request headers, with lower-case names. */
  readonly headers: Readonly<Record<string, string | readonly string[] | undefined>>
  /** `true` when the whole message is in. */
  readonly complete: boolean
  /** `true` when the stream emitted its `end` event. */
  readonly readableEnded: boolean
  /** The number of bytes in the buffer of the stream. */
  readonly readableLength: number
  /** Takes bytes from the buffer of the stream. */
  read(size?: number): Uint8Array | null
  /** Puts bytes back at the start of the stream. */
  unshift(chunk: Uint8Array): void
  /** Adds a listener for one event. */
  once(event: string, listener: (...args: unknown[]) => void): unknown
  /** Removes a listener. */
  removeListener(event: string, listener: (...args: unknown[]) => void): unknown
}

/** The members of a Node.js `ServerResponse` that {@link captureNodeResponse} and {@link writeNodeResponse} use. */
export interface NodeResponse {
  /** The status. */
  statusCode: number
  /** The headers set so far, with lower-case names. */
  getHeaders(): Readonly<Record<string, number | string | readonly string[] | undefined>>
  /** Sets a header. */
  setHeader(name: string, value: number | string | readonly string[]): unknown
  /** Writes the status and the headers. */
  writeHead(...args: any[]): unknown
  /** Writes a part of the body. */
  write(...args: any[]): boolean
  /** Writes the last part of the body. */
  end(...args: any[]): unknown
}

/** The options of {@link captureNodeResponse}. */
export interface CaptureOptions {
  /** The limit of the saved body: `maxResponseBytes` of the engine. */
  readonly limit: number
  /** Saves the response, for example with `engine.finish`. The response ends after it. */
  readonly save: (response: SavedResponse) => Promise<void>
  /** Gets an error of `save`. The response goes out all the same. */
  readonly onError: (error: unknown) => void
}

const CONSUMED =
  '[idempotency] A body parser or the handler read the request body before the middleware. Mount the middleware before the body parsers, or keep the raw bytes in req.rawBody.'

/**
 * Whether a request has a body, from its headers.
 *
 * @param headers - The request headers, with lower-case names.
 * @returns `true` for `Transfer-Encoding`, or a `Content-Length` over 0.
 */
export function hasNodeBody(
  headers: Readonly<Record<string, string | readonly string[] | undefined>>,
): boolean {
  if (headers['transfer-encoding'] !== undefined) return true
  const length = Number(headers['content-length'] ?? 0)
  return Number.isNaN(length) || length > 0
}

function readable(stream: NodeRequestStream): Promise<void> {
  return new Promise((resolve, reject) => {
    const settle = (error?: unknown) => {
      stream.removeListener('readable', onReadable)
      stream.removeListener('error', onError)
      stream.removeListener('close', onClose)
      if (error === undefined) resolve()
      else reject(error)
    }
    const onReadable = () => settle()
    const onError = (error: unknown) => settle(error)
    const onClose = () =>
      settle(new Error('[idempotency] The request closed before its body ended.'))
    stream.once('readable', onReadable)
    stream.once('error', onError)
    stream.once('close', onClose)
  })
}

// The whole body is in the buffer. A read of its exact size does not end the stream, so the
// bytes can go back.
function readBuffered(request: NodeRequestStream) {
  const length = request.readableLength
  return length > 0 ? request.read(length) : null
}

/**
 * Reads the raw body of a Node.js request, then puts the bytes back. A body parser, a
 * multipart parser or the handler after the middleware reads the same stream from the start.
 *
 * @param request - The request, for example `req` of Express or `ctx.req` of Koa.
 * @param limit - The most bytes to read: `maxBodyBytes` of the engine. For a longer body, the
 *   function stops after more than `limit` bytes, and the rest stays in the stream.
 * @returns The bytes of the body, or more than `limit` bytes of it.
 * @throws An `Error` when another reader took the body before the middleware.
 */
export async function readNodeBody(request: NodeRequestStream, limit: number): Promise<Uint8Array> {
  if (request.readableEnded) {
    if (hasNodeBody(request.headers)) throw new Error(CONSUMED)
    return new Uint8Array(0)
  }
  const chunks: Uint8Array[] = []
  let size = 0
  while (size <= limit) {
    if (request.complete) {
      const rest = readBuffered(request)
      if (rest !== null) chunks.push(rest)
      break
    }
    const chunk = request.read()
    if (chunk === null) await readable(request)
    else {
      chunks.push(chunk)
      size += chunk.byteLength
    }
  }
  const body = chunks.length === 1 ? (chunks[0] as Uint8Array) : concat(chunks)
  if (body.byteLength > 0) request.unshift(body)
  return body
}

interface BufferLike {
  from(text: string, encoding?: string): Uint8Array
  isEncoding(encoding: unknown): encoding is string
}

const { Buffer } = globalThis as unknown as { Buffer?: BufferLike }

function bytesOf(chunk: unknown, encoding: unknown): Uint8Array {
  if (chunk instanceof Uint8Array) return chunk
  const text = String(chunk)
  // Fastify gives `null` for the encoding, and a callback can take its place.
  return Buffer?.isEncoding(encoding) ? Buffer.from(text, encoding) : utf8(text)
}

function headerPairs(value: unknown): Array<[string, readonly string[]]> {
  if (Array.isArray(value)) {
    const pairs: Array<[string, readonly string[]]> = []
    if (value.length > 0 && Array.isArray(value[0])) {
      for (const [name, one] of value as Array<[string, unknown]>) pairs.push([name, valuesOf(one)])
    } else {
      for (let i = 0; i + 1 < value.length; i += 2)
        pairs.push([String(value[i]), valuesOf(value[i + 1])])
    }
    return pairs
  }
  if (value instanceof Object) {
    return Object.entries(value).map(([name, one]) => [name, valuesOf(one)])
  }
  return []
}

function valuesOf(value: unknown): readonly string[] {
  if (value === undefined || value === null) return []
  return Array.isArray(value) ? value.map(String) : [String(value)]
}

/**
 * Captures the response of the handler for the save. It wraps `writeHead`, `write` and `end`
 * of the response. The handler writes as usual, and each part goes out at once. `end` waits
 * for `save`, so that a retry after the response finds the completed record.
 *
 * @param response - The response, for example `res` of Express.
 * @param options - The limit, the save and the error report.
 * @returns A function that stops the capture, for example after an exception of the handler:
 *   then `end` does not call `save`.
 */
export function captureNodeResponse(response: NodeResponse, options: CaptureOptions): () => void {
  const { writeHead, write, end } = response
  const given = new Map<string, readonly string[]>()
  const chunks: Uint8Array[] = []
  let size = 0
  let stopped = false
  const keep = (chunk: unknown, encoding: unknown) => {
    if (stopped || chunk === undefined || chunk === null || chunk instanceof Function) return
    if (size > options.limit) return
    const bytes = bytesOf(chunk, encoding instanceof Function ? undefined : encoding)
    // A copy: the handler can use its buffer again after the write.
    chunks.push(bytes.slice(0, options.limit + 1 - size))
    size += bytes.byteLength
  }
  response.writeHead = function (this: NodeResponse, ...args: unknown[]) {
    if (!stopped) {
      const headers = args[1] instanceof Object ? args[1] : args[2]
      for (const [name, values] of headerPairs(headers)) given.set(name.toLowerCase(), values)
    }
    return writeHead.apply(this, args)
  }
  response.write = function (this: NodeResponse, ...args: unknown[]) {
    keep(args[0], args[1])
    return write.apply(this, args)
  }
  response.end = function (this: NodeResponse, ...args: unknown[]) {
    if (stopped) return end.apply(this, args)
    keep(args[0], args[1])
    stopped = true
    const all = new Map<string, readonly string[]>()
    for (const [name, value] of Object.entries(this.getHeaders())) {
      if (value !== undefined) all.set(name.toLowerCase(), valuesOf(value))
    }
    for (const [name, values] of given) all.set(name, values)
    const headers: Array<[string, string]> = []
    for (const [name, values] of all) for (const value of values) headers.push([name, value])
    const saved = { status: this.statusCode, headers, body: concat(chunks) }
    void options
      .save(saved)
      .then(undefined, options.onError)
      .then(() => end.apply(this, args))
    return this
  }
  return () => {
    stopped = true
  }
}

/**
 * Writes a saved response or a problem: the status, each header and the body.
 *
 * @param response - The response, for example `res` of Express.
 * @param saved - The response from `begin` of the engine.
 */
export function writeNodeResponse(response: NodeResponse, saved: SavedResponse): void {
  response.statusCode = saved.status
  const grouped = new Map<string, string[]>()
  for (const [name, value] of saved.headers)
    grouped.set(name, [...(grouped.get(name) ?? []), value])
  for (const [name, values] of grouped) {
    response.setHeader(name, values.length === 1 ? (values[0] as string) : values)
  }
  if (saved.body.byteLength === 0) response.end()
  else response.end(saved.body)
}
