import { isArray, isObject as isAnyObject, isPlainObject, isString } from '@sindresorhus/is'
import { Validator, type OutputUnit, type Schema, type SchemaDraft } from '@cfworker/json-schema'
import type { StandardSchemaV1 } from '@standard-schema/spec'
import { format, translate, type Message } from '@ember-formwright/ember'
import { messages } from './messages.ts'

/** The JSON Schema dialects that `jsonSchema()` reads. */
export type Draft = '2020-12' | '7'

/** One failed rule, before it becomes the text of an issue. */
export interface JsonSchemaIssue {
  /** The keyword that failed: `minLength`, `required`, `format`... */
  keyword: string
  /** The path of the field, from the root of the value: `['tags', 1]`. */
  path: (string | number)[]
  /** The value of the keyword in the schema: `2` for `minLength: 2`. */
  limit: unknown
  /** The English text of the validator library. */
  error: string
}

/** The options of `jsonSchema()`. */
export interface JsonSchemaOptions {
  /** The dialect. Default: the `$schema` of the schema, else 2020-12. */
  draft?: Draft
  /**
   * The text of an issue. Return `undefined` to keep the built-in message.
   * The built-in messages are in `@ember-formwright/json-schema/messages`.
   */
  message?: (issue: JsonSchemaIssue) => string | undefined
  /**
   * An object with an owner (a component or a service). With it, the app's translator
   * (`translator:main`) translates the built-in messages.
   */
  context?: object
}

type JsonObject = Record<string, unknown>

const isObject = (value: unknown): value is JsonObject => isPlainObject(value)

function draftOf(schema: unknown, draft?: Draft): SchemaDraft {
  if (draft) return draft
  const uri = isObject(schema) ? schema['$schema'] : undefined
  return isString(uri) && uri.includes('draft-07') ? '7' : '2020-12'
}

/** The segments of a JSON pointer (`#/properties/a~1b`), unescaped. */
function segments(pointer: string): string[] {
  const path = pointer.replace(/^#/, '')
  if (path === '' || path === '/') return []
  return path
    .slice(1)
    .split('/')
    .map(part => decodeURIComponent(part).replaceAll('~1', '/').replaceAll('~0', '~'))
}

/** The node at a pointer of the schema. A `$ref` segment follows the local reference. */
function schemaAt(root: unknown, pointer: string): unknown {
  let node: unknown = root
  for (const part of segments(pointer)) {
    if (!isObject(node) && !isArray(node)) return undefined
    const next: unknown = (node as JsonObject)[part]
    if (part === '$ref' && isString(next) && next.startsWith('#')) {
      node = schemaAt(root, next)
    } else {
      node = next
    }
  }
  return node
}

/** The value at a pointer of the instance. */
function valueAt(root: unknown, pointer: string): unknown {
  let node: unknown = root
  for (const part of segments(pointer)) {
    if (!isAnyObject(node)) return undefined
    node = (node as JsonObject)[part]
  }
  return node
}

/** An instance location (`#/tags/1`) as a path (`['tags', 1]`). */
function pathOf(location: string): (string | number)[] {
  return segments(location).map(part => (/^\d+$/.test(part) ? Number(part) : part))
}

/** Whether a location of the instance is another one, or is inside it. */
function isInside(location: string, container: string): boolean {
  return location === container || location.startsWith(`${container}/`)
}

/** A unit is a wrapper when another unit fails inside its keyword, for the same value. */
function isAncestor(unit: OutputUnit, of: OutputUnit): boolean {
  // The library reports the two forms of `dependencies` at one location; `issuesOf` splits them.
  if (unit.keyword === 'dependencies') return false
  return (
    of.keywordLocation.startsWith(`${unit.keywordLocation}/`) &&
    isInside(of.instanceLocation, unit.instanceLocation)
  )
}

/** The units that are no wrapper. */
const leavesOf = (units: OutputUnit[]): OutputUnit[] =>
  units.filter(unit => !units.some(other => isAncestor(unit, other)))

/** The branch of a failed `oneOf` or `anyOf` in which a unit fails. */
function branchOf(choice: OutputUnit, unit: OutputUnit): number | undefined {
  const prefix = `${choice.keywordLocation}/`
  if (!unit.keywordLocation.startsWith(prefix)) return undefined
  if (!isInside(unit.instanceLocation, choice.instanceLocation)) return undefined
  const index = Number(unit.keywordLocation.slice(prefix.length).split('/')[0])
  return Number.isInteger(index) ? index : undefined
}

/** Whether a unit says that the value is for a different branch: its type, or a `const` in it. */
function isMismatch(choice: OutputUnit, unit: OutputUnit): boolean {
  if (unit.keyword === 'type') return unit.instanceLocation === choice.instanceLocation
  const parent = unit.instanceLocation.replace(/\/[^/]*$/, '')
  return unit.keyword === 'const' && parent === choice.instanceLocation
}

/** The branch with the fewest mismatches, then with the fewest errors, then the first. */
function closestBranch(choice: OutputUnit, leaves: OutputUnit[]): number | undefined {
  const scores = new Map<number, { index: number; mismatches: number; errors: number }>()
  for (const unit of leaves) {
    const index = branchOf(choice, unit)
    if (index === undefined) continue
    const { mismatches, errors } = scores.get(index) ?? { mismatches: 0, errors: 0 }
    const mismatch = isMismatch(choice, unit) ? 1 : 0
    scores.set(index, { index, mismatches: mismatches + mismatch, errors: errors + 1 })
  }
  const [best] = [...scores.values()].sort(
    (a, b) => a.mismatches - b.mismatches || a.errors - b.errors || a.index - b.index,
  )
  return best?.index
}

/**
 * When a `oneOf` or `anyOf` fails, the library reports the errors of each branch. Keep the
 * closest branch: it is the one that the user most likely meant.
 */
function closestBranches(units: OutputUnit[]): OutputUnit[] {
  const choices = units.filter(u => u.keyword === 'oneOf' || u.keyword === 'anyOf')
  let kept = units
  for (const choice of choices) {
    // Count leaf errors only: a wrapper (`properties`) of a branch is not a mistake of its own.
    const best = closestBranch(choice, leavesOf(kept))
    kept = kept.filter(unit => {
      const branch = branchOf(choice, unit)
      return branch === undefined || branch === best
    })
  }
  return kept
}

function limitOf(schema: unknown, unit: OutputUnit): unknown {
  // shortcut: @cfworker/json-schema 4.1 spells this keyword location "dependantRequired"; remove
  // the replace when the library reports "dependentRequired".
  const location =
    unit.keyword === 'dependentRequired'
      ? unit.keywordLocation.replace(/dependantRequired$/, 'dependentRequired')
      : unit.keywordLocation
  return schemaAt(schema, location)
}

/** `dependencies` is the draft-07 name. Its schemas have units of their own. */
const isDependents = (keyword: string): boolean =>
  keyword === 'dependentRequired' || keyword === 'dependencies'

/** The issues of one unit: `required` and the dependents give one for each missing property. */
function issuesOf(schema: unknown, value: unknown, unit: OutputUnit): JsonSchemaIssue[] {
  const at = pathOf(unit.instanceLocation)
  const limit = limitOf(schema, unit)
  const instance = valueAt(value, unit.instanceLocation)
  const present = (key: string) => isObject(instance) && instance[key] !== undefined

  if (unit.keyword === 'required' && isArray(limit)) {
    return limit
      .filter((key): key is string => isString(key) && !present(key))
      .map(key => ({ keyword: 'required', path: [...at, key], limit, error: unit.error }))
  }
  if (isDependents(unit.keyword) && isObject(limit)) {
    return Object.entries(limit)
      .filter(([key]) => present(key))
      .flatMap(([, needed]) => (isArray(needed) ? needed : []))
      .filter((key): key is string => isString(key) && !present(key))
      .map(key => ({ keyword: 'required', path: [...at, key], limit, error: unit.error }))
  }
  return [{ keyword: unit.keyword, path: at, limit, error: unit.error }]
}

/** What a control stores when the user clears it. */
const isCleared = (value: unknown): boolean => value === null || value === ''

/** The cleared properties that make a unit fail: its own value, or the keys of its dependents. */
function clearedIn(schema: unknown, value: unknown, unit: OutputUnit): string[] {
  const location = unit.instanceLocation
  const instance = valueAt(value, location)
  if (isDependents(unit.keyword) || unit.keyword === 'dependentSchemas') {
    if (!isObject(instance)) return []
    return Object.keys(limitOf(schema, unit) ?? {})
      .filter(key => Object.hasOwn(instance, key) && isCleared(instance[key]))
      .map(key => `${location}/${encodeURI(key.replaceAll('~', '~0').replaceAll('/', '~1'))}`)
  }
  if (!isCleared(instance)) return []
  // The value of a list item stays: it has a place in the list.
  const parent = location.slice(0, Math.max(0, location.lastIndexOf('/')))
  return location !== '#' && isObject(valueAt(value, parent)) ? [location] : []
}

/** A copy of a value with no property at a location. The original does not change. */
function without(value: unknown, path: readonly string[]): unknown {
  const [key, ...rest] = path
  if (key === undefined) return value
  if (isArray(value))
    return value.map((item, i) => (String(i) === key ? without(item, rest) : item))
  if (!isObject(value)) return value
  const copy = { ...value }
  if (rest.length === 0) delete copy[key]
  else copy[key] = without(copy[key], rest)
  return copy
}

const withoutAll = (value: unknown, locations: Iterable<string>): unknown =>
  [...locations].reduce((rest, location) => without(rest, segments(location)), value)

/** The result of a validation, and the value that it is for: the one with no cleared fields. */
export interface ClearedResult {
  valid: boolean
  errors: OutputUnit[]
  value: unknown
}

/**
 * Validates a value. A control stores `null` or an empty text when the user clears it. Where the
 * schema does not accept that, the property counts as absent, so an optional field is valid.
 * A required one stays in the value and keeps its own error.
 */
export function validateCleared(
  validator: Validator,
  schema: unknown,
  value: unknown,
): ClearedResult {
  const cleared = new Set<string>()
  let current = value
  let result = validator.validate(current)
  while (!result.valid) {
    const found = result.errors.flatMap(unit => clearedIn(schema, current, unit))
    if (found.length === 0) break
    found.forEach(location => cleared.add(location))
    current = withoutAll(value, cleared)
    result = validator.validate(current)
  }
  if (result.valid || cleared.size === 0) return { ...result, value: current }

  const required = new Set(
    leavesOf(closestBranches(result.errors))
      .flatMap(unit => issuesOf(schema, current, unit))
      .filter(issue => issue.keyword === 'required')
      .map(issue => issue.path.join('/')),
  )
  const optional = [...cleared].filter(at => !required.has(segments(at).join('/')))
  if (optional.length === cleared.size) return { ...result, value: current }
  current = withoutAll(value, optional)
  return { ...validator.validate(current), value: current }
}

const FORMATS: Record<string, Message> = {
  email: messages.email,
  'idn-email': messages.email,
  uri: messages.uri,
  url: messages.uri,
  'uri-reference': messages.uri,
  date: messages.date,
  'date-time': messages.dateTime,
  time: messages.time,
}

const TYPES: Record<string, Message> = {
  string: messages.typeString,
  number: messages.typeNumber,
  integer: messages.typeInteger,
  boolean: messages.typeBoolean,
}

const BY_KEYWORD: Record<string, Message> = {
  required: messages.required,
  minLength: messages.minLength,
  maxLength: messages.maxLength,
  minimum: messages.minimum,
  maximum: messages.maximum,
  exclusiveMinimum: messages.exclusiveMinimum,
  exclusiveMaximum: messages.exclusiveMaximum,
  multipleOf: messages.multipleOf,
  minItems: messages.minItems,
  maxItems: messages.maxItems,
  uniqueItems: messages.uniqueItems,
  pattern: messages.pattern,
  enum: messages.choice,
  const: messages.choice,
  not: messages.not,
  oneOf: messages.oneOf,
}

/** The message for a value of the wrong type: the first type that is not `null`. */
function typeMessage(limit: unknown): Message {
  const type = (isArray(limit) ? limit : [limit]).find(t => t !== 'null')
  return (isString(type) && TYPES[type]) || messages.invalid
}

/** The built-in message of an issue, and the values for its placeholders. */
function messageOf(issue: JsonSchemaIssue): [Message, Record<string, unknown>] {
  if (issue.keyword === 'format' && isString(issue.limit)) {
    return [FORMATS[issue.limit] ?? messages.format, { format: issue.limit }]
  }
  if (issue.keyword === 'type') return [typeMessage(issue.limit), {}]
  const limit = issue.limit
  return [BY_KEYWORD[issue.keyword] ?? messages.invalid, { limit, count: limit }]
}

/**
 * A Standard Schema validator from a JSON Schema (2020-12 or draft-07), for a Formwright form's
 * `@validator`. It reports one issue for each failed rule, on the path of its field. A wrapper
 * keyword (`properties`, `items`, `$ref`...) gives no issue of its own. It uses no `eval`, so it
 * works under a strict Content Security Policy.
 *
 * An optional property that the user cleared (`null` or an empty text) is valid: where the schema
 * does not accept that value, it counts as absent. The `value` of the result does not have it.
 */
export function jsonSchema<T = unknown>(
  schema: object | boolean,
  options: JsonSchemaOptions = {},
): StandardSchemaV1<T, T> {
  const validator = new Validator(schema as Schema, draftOf(schema, options.draft), false)
  const text = (issue: JsonSchemaIssue): string => {
    const custom = options.message?.(issue)
    if (custom !== undefined) return custom
    const [message, values] = messageOf(issue)
    return options.context ? translate(options.context, message, values) : format(message, values)
  }

  return {
    '~standard': {
      version: 1,
      vendor: 'formwright-json-schema',
      validate(value: unknown) {
        const result = validateCleared(validator, schema, value)
        if (result.valid) return { value: result.value as T }
        const leaves = leavesOf(closestBranches(result.errors))
        const seen = new Set<string>()
        const issues: StandardSchemaV1.Issue[] = []
        for (const issue of leaves.flatMap(unit => issuesOf(schema, result.value, unit))) {
          const message = text(issue)
          const key = `${issue.path.join('.')}\u0000${message}`
          if (seen.has(key)) continue
          seen.add(key)
          issues.push({ message, path: issue.path })
        }
        return { issues }
      },
    },
  }
}
