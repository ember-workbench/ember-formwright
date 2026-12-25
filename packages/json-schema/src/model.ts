import { isArray, isPlainObject } from '@sindresorhus/is'
import type { FieldDescriptor } from './fields.ts'

/** A copy of a plain value, at each level, as of a `default`: the form edits the copy. */
export function copyOf(value: unknown): unknown {
  if (isArray(value)) return value.map(item => copyOf(item))
  if (!isPlainObject(value)) return value
  return Object.fromEntries(Object.entries(value).map(([key, item]) => [key, copyOf(item)]))
}

/**
 * The value of a field with no default: an empty object for an object or a choice (with the
 * defaults of its fields), an empty list for a list, and nothing for one value.
 */
function emptyValue(field: FieldDescriptor): unknown {
  if (field.kind === 'list') return []
  if (field.kind === 'object') return defaultsOf(field.fields ?? [])
  if (field.kind === 'choice') return {}
  return undefined
}

/** The value that a new model gets for a field: a copy of its `default`, else its empty value. */
function startValue(field: FieldDescriptor): unknown {
  const value = field.schema['default']
  return value === undefined ? emptyValue(field) : copyOf(value)
}

/** A new value from the `default` of each field. An object gets its own defaults; a list is empty. */
export function defaultsOf(fields: readonly FieldDescriptor[]): Record<string, unknown> {
  const model: Record<string, unknown> = {}
  for (const field of fields) {
    const value = startValue(field)
    if (value !== undefined) model[field.key] = value
  }
  return model
}

/** The value of an object, a choice or a list in a model. With none, the model gets one. */
function containerAt(record: Record<string, unknown>, field: FieldDescriptor): unknown {
  const value = record[field.key]
  if (value !== undefined && value !== null) return value
  const made = startValue(field) ?? emptyValue(field)
  // A plain write: on Ember 6, `set` here is a backtracking error, because it runs in a render.
  // shortcut: a template that showed the empty key before this write does not update.
  record[field.key] = made
  return made
}

/**
 * Gives a model the objects and lists that its schema has and it does not, so that nested forms
 * and lists have a value to edit. It does not change a value that is there.
 */
export function fillContainers(model: object, fields: readonly FieldDescriptor[]): void {
  for (const field of fields) {
    if (field.kind === 'field') continue
    const value = containerAt(model as Record<string, unknown>, field)
    if (field.kind === 'object' && isPlainObject(value)) fillContainers(value, field.fields ?? [])
  }
}
