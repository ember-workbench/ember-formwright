import { concat, sha256Hex, utf8 } from './hash.ts'

/** The parts of a request that make its fingerprint. */
export interface FingerprintInput {
  /** The request method. It is put in upper case. */
  readonly method: string
  /** The request target as received: the path and the query string. */
  readonly target: string
  /** The `Content-Type` header, if any. */
  readonly contentType?: string | null | undefined
  /** The raw body bytes. */
  readonly body: Uint8Array
}

/** The value of a `boundary` parameter, `undefined` when it is empty, `null` for another parameter. */
function boundaryParameter(parameter: string): string | undefined | null {
  const equals = parameter.indexOf('=')
  if (equals < 0 || parameter.slice(0, equals).trim().toLowerCase() !== 'boundary') return null
  let value = parameter.slice(equals + 1).trim()
  if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) value = value.slice(1, -1)
  return value || undefined
}

/**
 * The boundary of a `multipart/form-data` content type.
 *
 * @param contentType - The value of the `Content-Type` header.
 * @returns The boundary, or `undefined` for another media type or no boundary parameter.
 */
export function boundaryOf(contentType: string | null | undefined): string | undefined {
  if (!contentType) return undefined
  const [type, ...parameters] = contentType.split(';')
  if (type?.trim().toLowerCase() !== 'multipart/form-data') return undefined
  for (const parameter of parameters) {
    const value = boundaryParameter(parameter)
    if (value !== null) return value
  }
  return undefined
}

function indexOf(haystack: Uint8Array, needle: Uint8Array, from: number): number {
  const first = needle[0]
  const last = haystack.length - needle.length
  outer: for (let i = from; i <= last; i++) {
    if (haystack[i] !== first) continue
    for (let j = 1; j < needle.length; j++) if (haystack[i + j] !== needle[j]) continue outer
    return i
  }
  return -1
}

const CRLF = utf8('\r\n')
const DASH = 0x2d

/**
 * Splits a `multipart/form-data` body into its parts, without the boundary lines. A browser
 * makes a new boundary for each send, so the fingerprint uses the parts only.
 *
 * @param body - The raw body.
 * @param boundary - The boundary from {@link boundaryOf}.
 * @returns The bytes of each part (headers and content), or `null` when the body has no
 *   delimiter or no closing delimiter.
 */
export function multipartParts(body: Uint8Array, boundary: string): Uint8Array[] | null {
  const delimiter = utf8(`--${boundary}`)
  const next = concat([CRLF, delimiter])
  let position: number
  if (indexOf(body.subarray(0, delimiter.length), delimiter, 0) === 0) position = 0
  else {
    const found = indexOf(body, next, 0)
    if (found < 0) return null
    position = found + 2
  }
  const parts: Uint8Array[] = []
  for (;;) {
    position += delimiter.length
    if (body[position] === DASH && body[position + 1] === DASH) return parts
    const lineEnd = indexOf(body, CRLF, position)
    if (lineEnd < 0) return null
    const start = lineEnd + 2
    const end = indexOf(body, next, start)
    if (end < 0) return null
    parts.push(body.subarray(start, end))
    position = end + 2
  }
}

/**
 * The fingerprint of a request: the hex SHA-256 of the method, the target and the body, with
 * a line feed between each part. For `multipart/form-data`, the body is
 * `multipart/form-data` LF, then the hex SHA-256 of each part and LF.
 *
 * @param input - The method, the target, the content type and the body.
 * @returns 64 lower-case hex characters.
 */
export async function fingerprint(input: FingerprintInput): Promise<string> {
  let body = input.body
  const boundary = boundaryOf(input.contentType)
  const parts = boundary === undefined ? null : multipartParts(body, boundary)
  if (parts !== null) {
    const digests = await Promise.all(parts.map(part => sha256Hex(part)))
    body = utf8(`multipart/form-data\n${digests.map(digest => `${digest}\n`).join('')}`)
  }
  return sha256Hex(concat([utf8(`${input.method.toUpperCase()}\n${input.target}\n`), body]))
}
