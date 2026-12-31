import { isArray, isNumber, isPlainObject, isString } from '@sindresorhus/is'
import { Validator, type Schema } from '@cfworker/json-schema'
import { isDevelopingApp, macroCondition } from '@embroider/macros'
import { hasControl } from '@ember-formwright/ember'
import { copyOf } from './model.ts'
import { validateCleared } from './validator.ts'

/** A JSON Schema object, as the walker reads it. */
export type SchemaObject = Record<string, unknown>

/** The keys of `x-formwright`, and of each entry of `@hints`. */
export interface FieldHint {
  /** A control name. It wins over the control map. */
  control?: string
  label?: string
  hint?: string
  placeholder?: string
  /** Fields with an order come first, lowest first. The others keep the schema order. */
  order?: number
  /** The field does not render. Its value stays in the model. */
  hidden?: boolean
  /** A string with no `maxLength` renders as a textarea. */
  multiline?: boolean
  /** Shows, hides, enables or disables the field when a value matches a schema. */
  rule?: FieldRule
}

/**
 * `x-formwright.rule`: the effect applies while the value at `when.path` (from the root of the
 * model) matches `when.schema`, as a JSON Forms rule does.
 */
export interface FieldRule {
  effect: 'show' | 'hide' | 'enable' | 'disable'
  when: { path: string; schema: object }
}

/** Hints by the dotted path of the field: `address.city`. A list item field has no index: `lines.sku`. */
export type FieldHints = Record<string, FieldHint>

/** One option of a choice field. */
export interface FieldOption {
  value: unknown
  label: string
}

/** One property of a schema, as a form renders it. */
export interface FieldDescriptor {
  /** The property name. Its path in the form or item form that holds it. */
  key: string
  /** The dotted path from the root of the schema, with no list index: `lines.sku`. */
  path: string
  /**
   * `field` for one value, `object` for a nested form, `list` for an array of objects, `choice`
   * for a `oneOf` or `anyOf` of objects: the form renders the fields of one branch.
   */
  kind: 'field' | 'object' | 'list' | 'choice'
  /** The schema of the property, with `$ref` and `allOf` resolved. */
  schema: SchemaObject
  label: string
  hint?: string
  placeholder?: string
  required: boolean
  /** The control names for a `field`, best first. `pickControl` takes the first registered one. */
  controls: string[]
  /** The options of a choice field: an `enum`, `const` branches, or an array of an `enum`. */
  options?: FieldOption[]
  /** The fields of an `object`, or of one item of a `list`. */
  fields?: FieldDescriptor[]
  /** The schema logic of an `object` or of one item of a `list`: branches and dependents. */
  logic?: FieldLogic
  /** The branches of a `choice`. */
  branches?: Branch[]
  /** The property that picks the branch of a `choice`, when each branch has a `const` for it. */
  discriminator?: string
  /** The rule of the field, from `x-formwright` or `@hints`. */
  rule?: FieldRule
  /** Set by `activeFields` when a rule disables the field. */
  disabled?: boolean
}

/** What the logic of a schema adds while it is active: required properties and more fields. */
export interface LogicPart {
  required: string[]
  fields: FieldDescriptor[]
}

/**
 * The logic of one object: `if`/`then`/`else` (also inside `allOf`), and the parts that a property
 * turns on (`dependentRequired`, `dependentSchemas`, and draft-07 `dependencies`).
 */
export interface FieldLogic {
  conditions: { test: SchemaObject; then: LogicPart; else: LogicPart }[]
  dependents: { key: string; part: LogicPart }[]
}

/** One branch of a `choice`. */
export interface Branch {
  title: string
  /** The `const` of the discriminator in this branch. */
  value?: unknown
  schema: SchemaObject
  fields: FieldDescriptor[]
  logic: FieldLogic
}

/** The options of `fieldsOf()`. */
export interface FieldsOfOptions {
  /** Hints by path. They win over `x-formwright` in the schema. */
  hints?: FieldHints
}

const isObject = (value: unknown): value is SchemaObject => isPlainObject(value)

/** The object at a key of a schema, or an empty one. */
function objectAt(schema: SchemaObject, key: string): SchemaObject {
  const value = schema[key]
  return isObject(value) ? value : {}
}

/** The node at a local reference (`#/$defs/Address`). */
function at(root: SchemaObject, ref: string): SchemaObject | undefined {
  let node: unknown = root
  for (const raw of ref.replace(/^#\/?/, '').split('/').filter(Boolean)) {
    const part = decodeURIComponent(raw).replaceAll('~1', '/').replaceAll('~0', '~')
    node = isObject(node) ? node[part] : undefined
  }
  return isObject(node) ? node : undefined
}

/** Where `resolveSchema` keeps the `if`/`then`/`else` of the merged `allOf` parts. */
const CONDITIONS = '$formwrightConditions'

/** A schema with its local `$ref` merged in: the siblings of the `$ref` win. */
function withRef(root: SchemaObject, schema: SchemaObject, depth: number): SchemaObject {
  const ref = schema['$ref']
  if (!isString(ref) || !ref.startsWith('#')) return schema
  const { $ref: _ref, ...siblings } = schema
  return { ...resolveSchema(root, at(root, ref), depth + 1), ...siblings }
}

/** The merge of one key that holds an object: the keys of `part` win. */
const mergeObject = (merged: SchemaObject, part: SchemaObject, key: string) => ({
  ...(merged[key] as SchemaObject),
  ...(part[key] as SchemaObject),
})

/** What two parts need for one property: the names of both, or a schema with both. */
function mergeNeeds(a: unknown, b: unknown): unknown {
  if (isArray(a) && isArray(b)) return [...new Set([...a, ...b])]
  const schemaOf = (needs: unknown) => (isArray(needs) ? { required: needs } : needs)
  return { allOf: [schemaOf(a), schemaOf(b)] }
}

/** The merge of one keyword that says what a property needs. It keeps the needs of both. */
function mergeDependents(merged: SchemaObject, part: SchemaObject, keyword: string): SchemaObject {
  const all = { ...(merged[keyword] as SchemaObject) }
  for (const [key, needs] of Object.entries({ ...(part[keyword] as SchemaObject) })) {
    all[key] = Object.hasOwn(all, key) ? mergeNeeds(all[key], needs) : needs
  }
  return all
}

/** The merge of `required`: the names of both, with no repeat. */
const mergeRequired = (merged: SchemaObject, part: SchemaObject): string[] => [
  ...new Set([
    ...((merged['required'] as string[] | undefined) ?? []),
    ...((part['required'] as string[] | undefined) ?? []),
  ]),
]

/** The merge of one `allOf` part into the schema that the earlier parts made. */
function mergePart(merged: SchemaObject, part: SchemaObject): SchemaObject {
  return {
    ...merged,
    ...part,
    dependentRequired: mergeDependents(merged, part, 'dependentRequired'),
    dependentSchemas: mergeDependents(merged, part, 'dependentSchemas'),
    dependencies: mergeDependents(merged, part, 'dependencies'),
    properties: mergeObject(merged, part, 'properties'),
    required: mergeRequired(merged, part),
  }
}

/** The `if`/`then`/`else` that one resolved `allOf` part brings. */
function conditionsOfPart(part: SchemaObject): SchemaObject[] {
  const own = isObject(part['if'])
    ? [{ if: part['if'], then: part['then'], else: part['else'] }]
    : []
  return [...own, ...((part[CONDITIONS] as SchemaObject[] | undefined) ?? [])]
}

/** A schema with its `allOf` merged in. The conditions of the parts go to `CONDITIONS`. */
function withAllOf(root: SchemaObject, schema: SchemaObject, depth: number): SchemaObject {
  const parts = schema['allOf']
  if (!isArray(parts)) return schema
  const { allOf: _allOf, ...rest } = schema
  const resolved = [...parts.map(p => resolveSchema(root, p, depth + 1)), rest]
  const merged = resolved.reduce(mergePart, {})
  const conditions = resolved.flatMap(conditionsOfPart)
  const { if: _if, then: _then, else: _else, ...withoutBranch } = merged
  return { ...withoutBranch, [CONDITIONS]: conditions }
}

/** A schema with its local `$ref` and its `allOf` merged in. */
export function resolveSchema(root: SchemaObject, node: unknown, depth = 0): SchemaObject {
  if (!isObject(node) || depth > 32) return {}
  return withAllOf(root, withRef(root, node, depth), depth)
}

/** The types of a schema, with `null` left out. */
function typesOf(schema: SchemaObject): string[] {
  const type = schema['type']
  const types = isArray(type) ? type : isString(type) ? [type] : []
  return types.filter((t): t is string => isString(t) && t !== 'null')
}

/** `startsOn`, `billing_address` or `US` as `Starts on`, `Billing address`, `US`. */
export function sentenceCase(key: string): string {
  const words = key
    .replace(/([a-z0-9])([A-Z])/g, '$1 $2')
    .replace(/[_-]+/g, ' ')
    .trim()
    .split(/\s+/)
    // An acronym (US, IBAN) keeps its capitals.
    .map(word => (word.length > 1 && word === word.toUpperCase() ? word : word.toLowerCase()))
    .join(' ')
  return words.charAt(0).toUpperCase() + words.slice(1)
}

/** The options of a choice: `enum`, or `oneOf`/`anyOf` branches that each have a `const`. */
function optionsOf(schema: SchemaObject): FieldOption[] | undefined {
  const values = schema['enum']
  if (isArray(values)) return values.map(value => ({ value, label: sentenceCase(String(value)) }))
  const branches = schema['oneOf'] ?? schema['anyOf']
  if (
    isArray(branches) &&
    branches.length > 0 &&
    branches.every(b => isObject(b) && 'const' in b)
  ) {
    return (branches as SchemaObject[]).map(b => ({
      value: b['const'],
      label: isString(b['title']) ? b['title'] : sentenceCase(String(b['const'])),
    }))
  }
  return undefined
}

/** A choice of `count` options: a radio group, a select, or a combobox. */
function choiceControls(count: number): string[] {
  if (count <= 4) return ['radio', 'select']
  if (count <= 15) return ['select', 'native-select']
  return ['combobox', 'select']
}

const FORMATS = new Map<unknown, readonly string[]>([
  ['date', ['date-picker', 'date']],
  ['date-time', ['datetime', 'input']],
  ['time', ['time', 'input']],
  ['email', ['email', 'input']],
  ['idn-email', ['email', 'input']],
  ['uri', ['url', 'input']],
  ['url', ['url', 'input']],
  ['color', ['color', 'input']],
])

function numberControls(schema: SchemaObject): string[] {
  const min = schema['minimum']
  const max = schema['maximum']
  const step = isNumber(schema['multipleOf']) ? schema['multipleOf'] : 1
  // A short range is easier to pick with a slider than to type.
  if (isNumber(min) && isNumber(max) && (max - min) / step <= 20) return ['slider', 'number']
  return ['number', 'input']
}

function stringControls(schema: SchemaObject, hint: FieldHint): string[] {
  const byFormat = FORMATS.get(schema['format'])
  if (byFormat) return [...byFormat]
  const maxLength = schema['maxLength']
  if ((isNumber(maxLength) && maxLength > 200) || hint.multiline) return ['textarea']
  return ['input']
}

/** The controls of an array of values: a group, when its items have options. */
function arrayControls(schema: SchemaObject): string[] {
  return optionsOf(objectAt(schema, 'items')) ? ['checkbox-group', 'toggle-group'] : ['input']
}

function controlsOfType(schema: SchemaObject, hint: FieldHint): string[] {
  const types = typesOf(schema)
  if (types.includes('array')) return arrayControls(schema)
  if (types.includes('boolean')) return ['switch', 'checkbox']
  if (types.includes('integer') || types.includes('number')) return numberControls(schema)
  return stringControls(schema, hint)
}

/** The control names for a schema that holds one value, best first. */
export function controlsFor(schema: SchemaObject, hint: FieldHint = {}): string[] {
  if (hint.control) return [hint.control]
  const options = optionsOf(schema)
  return options ? choiceControls(options.length) : controlsOfType(schema, hint)
}

/** A warning in development builds only. */
export function devWarn(message: string): void {
  if (macroCondition(isDevelopingApp())) console.warn(message)
}

/** The first control name that is registered. With none, `input`, and a warning in development. */
export function pickControl(names: readonly string[]): string {
  const name = names.find(hasControl)
  if (name) return name
  devWarn(`Formwright: no control is registered for ${names.join(', ')}; the field uses "input"`)
  return 'input'
}

function isObjectSchema(schema: SchemaObject): boolean {
  return typesOf(schema).includes('object') || isObject(schema['properties'])
}

interface Walk {
  root: SchemaObject
  hints: FieldHints
}

/** The root of each schema that `matches` gets from the walk: a condition, a branch or a rule. */
const roots = new WeakMap<object, SchemaObject>()

/**
 * A part of the schema to validate alone. It is a copy, so two roots can share the original. It has
 * no `$id`: the definitions of the root can have the same one, and that is an error.
 */
function subschema(walk: Walk, part: SchemaObject): SchemaObject {
  const { $id: _$id, id: _id, ...copy } = part
  roots.set(copy, walk.root)
  return copy
}

/** The hint of a path: `x-formwright` of the schema, then `@hints`. */
function hintOf(walk: Walk, schema: SchemaObject, path: string): FieldHint {
  const own = isObject(schema['x-formwright']) ? (schema['x-formwright'] as FieldHint) : {}
  return { ...own, ...walk.hints[path] }
}

/** The label, hint and placeholder of a field. */
function textsOf(key: string, schema: SchemaObject, hint: FieldHint) {
  const description = isString(schema['description']) ? schema['description'] : undefined
  const help = hint.hint ?? description
  return {
    label: hint.label ?? (isString(schema['title']) ? schema['title'] : sentenceCase(key)),
    ...(help === undefined ? {} : { hint: help }),
    ...(hint.placeholder === undefined ? {} : { placeholder: hint.placeholder }),
  }
}

/** The part of a descriptor that depends on its kind. */
type Shape = Pick<FieldDescriptor, 'kind'> &
  Partial<Pick<FieldDescriptor, 'controls' | 'options' | 'fields' | 'logic'>> &
  Partial<Pick<FieldDescriptor, 'branches' | 'discriminator'>>

/** The shape of a nested form (`object`), or of one item of a list (`list`). */
function nestedShape(
  walk: Walk,
  kind: 'object' | 'list',
  container: SchemaObject,
  path: string,
): Shape {
  const fields = describe(walk, container, path)
  return { kind, fields, logic: logicFor(walk, container, path) }
}

/** The shape of a property that holds one value, or an array of values. */
function valueShape(schema: SchemaObject, hint: FieldHint, items: SchemaObject | undefined): Shape {
  const options = optionsOf(schema) ?? (items ? optionsOf(items) : undefined)
  return {
    kind: 'field',
    controls: controlsFor(schema, hint),
    ...(options ? { options } : {}),
  }
}

/** The kind of a property, and what goes with it: branches, child fields or controls. */
function shapeOf(walk: Walk, schema: SchemaObject, hint: FieldHint, path: string): Shape {
  const items = isObject(schema['items']) ? resolveSchema(walk.root, schema['items']) : undefined
  if (hint.control) return valueShape(schema, hint, items)
  const branches = branchesOf(walk, schema, path)
  if (branches) return { kind: 'choice', ...branches }
  if (isObjectSchema(schema) && !optionsOf(schema)) return nestedShape(walk, 'object', schema, path)
  if (typesOf(schema).includes('array') && items && isObjectSchema(items))
    return nestedShape(walk, 'list', items, path)
  return valueShape(schema, hint, items)
}

/** The data of one property of an object schema. */
interface Property {
  key: string
  raw: unknown
  path: string
  required: boolean
}

function describeProperty(walk: Walk, property: Property): FieldDescriptor | undefined {
  const { key, raw, path, required } = property
  const schema = resolveSchema(walk.root, raw)
  const hint = hintOf(walk, schema, path)
  if (hint.hidden) return undefined
  if (hint.rule) roots.set(hint.rule.when.schema, walk.root)
  const base = {
    key,
    path,
    schema,
    required,
    controls: [] as string[],
    ...textsOf(key, schema, hint),
  }
  const field: FieldDescriptor = {
    ...base,
    ...(hint.rule ? { rule: hint.rule } : {}),
    ...shapeOf(walk, schema, hint, path),
  }
  if (field.kind === 'field') fieldSchemas.set(field, subschema(walk, schema))
  return field
}

/** Fields with an order come first, lowest first. The others keep the schema order. */
function byOrder(
  a: { order: number | undefined; index: number },
  b: { order: number | undefined; index: number },
): number {
  if (a.order === undefined && b.order === undefined) return a.index - b.index
  if (a.order === undefined) return 1
  if (b.order === undefined) return -1
  return a.order - b.order || a.index - b.index
}

function describe(walk: Walk, container: SchemaObject, prefix: string): FieldDescriptor[] {
  const properties = isObject(container['properties']) ? container['properties'] : {}
  const required = new Set(isArray(container['required']) ? container['required'] : [])
  return Object.entries(properties)
    .map(([key, raw], index) => {
      const path = prefix ? `${prefix}.${key}` : key
      const field = describeProperty(walk, { key, raw, path, required: required.has(key) })
      return { field, index, order: field ? hintOf(walk, field.schema, path).order : undefined }
    })
    .filter((d): d is { field: FieldDescriptor; index: number; order: number | undefined } =>
      Boolean(d.field),
    )
    .sort(byOrder)
    .map(d => d.field)
}

/** The required keys and the new fields of one part of the logic. */
function partOf(walk: Walk, raw: unknown, prefix: string, base: Set<string>): LogicPart {
  const part = resolveSchema(walk.root, raw)
  const required = isArray(part['required']) ? part['required'].filter(isString) : []
  const properties = isObject(part['properties']) ? part['properties'] : {}
  const extra = Object.fromEntries(Object.entries(properties).filter(([key]) => !base.has(key)))
  return { required, fields: describe(walk, { properties: extra, required }, prefix) }
}

/** The `if`/`then`/`else` of a container, also the ones that the `allOf` merge kept. */
function conditionsOf(container: SchemaObject): SchemaObject[] {
  const own = isObject(container['if'])
    ? [{ if: container['if'], then: container['then'], else: container['else'] }]
    : []
  return [...((container[CONDITIONS] as SchemaObject[] | undefined) ?? []), ...own]
}

/** The parts that a property turns on. */
function dependentsFor(
  walk: Walk,
  container: SchemaObject,
  prefix: string,
  base: Set<string>,
): FieldLogic['dependents'] {
  // Draft-07 `dependencies` holds both forms: a list of names, or a schema.
  const legacy = objectAt(container, 'dependencies')
  const dependents: FieldLogic['dependents'] = []
  for (const [key, names] of Object.entries({
    ...objectAt(container, 'dependentRequired'),
    ...legacy,
  })) {
    if (isArray(names))
      dependents.push({ key, part: { required: names.filter(isString), fields: [] } })
  }
  for (const [key, raw] of Object.entries({
    ...objectAt(container, 'dependentSchemas'),
    ...legacy,
  })) {
    if (isObject(raw)) dependents.push({ key, part: partOf(walk, raw, prefix, base) })
  }
  return dependents
}

function logicFor(walk: Walk, container: SchemaObject, prefix: string): FieldLogic {
  // Also the properties with no field: a hidden one, and the discriminator of a branch.
  const base = new Set(Object.keys({ ...(container['properties'] as SchemaObject) }))
  const conditions = conditionsOf(container).map(c => ({
    test: subschema(walk, resolveSchema(walk.root, c['if'])),
    then: partOf(walk, c['then'] ?? {}, prefix, base),
    else: partOf(walk, c['else'] ?? {}, prefix, base),
  }))
  return { conditions, dependents: dependentsFor(walk, container, prefix, base) }
}

/** The `const` of a property in a branch, if it has one. */
function constOf(branch: SchemaObject, key: string): unknown {
  const prop = isObject(branch['properties']) ? branch['properties'][key] : undefined
  return isObject(prop) ? prop['const'] : undefined
}

/** The property for which each branch has a different `const`, if there is one. */
function discriminatorOf(branches: SchemaObject[]): string | undefined {
  const [first] = branches
  const keys = first && isObject(first['properties']) ? Object.keys(first['properties']) : []
  return keys.find(key => {
    const values = branches.map(b => constOf(b, key))
    return values.every(v => v !== undefined) && new Set(values).size === values.length
  })
}

/** A branch with the `properties` next to the `oneOf`: they are in the value for each branch. */
function withSiblings(schema: SchemaObject, branch: SchemaObject): SchemaObject {
  if (!isObject(schema['properties'])) return branch
  const { oneOf: _oneOf, anyOf: _anyOf, ...siblings } = schema
  return mergePart(siblings, branch)
}

/** A `oneOf` or `anyOf` of objects: its branches, and the discriminator if there is one. */
function branchesOf(
  walk: Walk,
  schema: SchemaObject,
  path: string,
): Pick<FieldDescriptor, 'branches' | 'discriminator'> | undefined {
  const raw = schema['oneOf'] ?? schema['anyOf']
  if (!isArray(raw) || optionsOf(schema)) return undefined
  const own = raw.map(b => resolveSchema(walk.root, b))
  if (own.length < 2 || !own.every(isObjectSchema)) return undefined
  const resolved = own.map(b => withSiblings(schema, b))
  const discriminator = discriminatorOf(resolved)
  const branches = resolved.map((branch, index): Branch => {
    const fields = describe(walk, branch, path).filter(f => f.key !== discriminator)
    return {
      title: isString(own[index]!['title']) ? own[index]!['title'] : `Option ${index + 1}`,
      ...(discriminator ? { value: constOf(branch, discriminator) } : {}),
      // Without the siblings: a missing sibling does not say that the value is for another branch.
      schema: subschema(walk, own[index]!),
      fields,
      logic: logicFor(walk, branch, path),
    }
  })
  return { branches, ...(discriminator ? { discriminator } : {}) }
}

/** The control names of a branch picker for `count` branches, best first. */
export function branchControls(count: number): string[] {
  return count <= 4 ? ['toggle-group', 'radio'] : ['select', 'native-select']
}

/** The logic of the root of a schema. */
export function logicOf(schema: object, options: FieldsOfOptions = {}): FieldLogic {
  const root = schema as SchemaObject
  const walk = { root, hints: options.hints ?? {} }
  const resolved = resolveSchema(root, root)
  return logicFor(walk, resolved, '')
}

const validators = new WeakMap<object, Validator>()

/** A schema with the definitions of its root: a `$ref` inside a part points to them. */
function withDefinitions(schema: SchemaObject): SchemaObject {
  const root = roots.get(schema)
  if (!root) return schema
  const definitions = ['$defs', 'definitions'].filter(key => isObject(root[key]))
  const merged = definitions.map(key => [key, mergeObject(root, schema, key)])
  return { ...schema, ...Object.fromEntries(merged) }
}

/** The schema that a node inside a part points to with a local `$ref`, if it has one. */
export function refIn(part: SchemaObject, node: SchemaObject): SchemaObject | undefined {
  const ref = node['$ref']
  return isString(ref) && ref.startsWith('#') ? at(withDefinitions(part), ref) : undefined
}

/** The validator of a schema. Each schema gets one. */
function validatorOf(schema: object): Validator {
  let validator = validators.get(schema)
  if (!validator) {
    // A copy at each level: the library writes the absolute URI of each `$ref` on the schema, and
    // the validator of the form, which can have an `$id`, reads the same objects.
    const own = copyOf(withDefinitions(schema as SchemaObject)) as Schema
    validator = new Validator(own, '2020-12', true)
    validators.set(schema, validator)
  }
  return validator
}

/** Whether a value matches a schema. */
export function matches(schema: object, value: unknown): boolean {
  return validatorOf(schema).validate(value).valid
}

/** Whether a value matches a schema when its cleared optional fields count as absent. */
export function matchesCleared(schema: object, value: unknown): boolean {
  return validateCleared(validatorOf(schema), withDefinitions(schema as SchemaObject), value).valid
}

/** The schema of each field that holds one value, to test alone. */
const fieldSchemas = new WeakMap<FieldDescriptor, SchemaObject>()

/** Whether the user cleared an optional field, and its schema does not accept the empty value. */
function isAbsent(field: FieldDescriptor, value: unknown): boolean {
  if (field.required || (value !== null && value !== '')) return false
  const schema = fieldSchemas.get(field)
  return schema !== undefined && !matches(schema, value)
}

/** A value with no cleared optional fields, as `jsonSchema()` reads it: for the conditions. */
function withoutCleared(fields: readonly FieldDescriptor[], value: unknown): unknown {
  if (!isObject(value)) return value
  const result = { ...value }
  for (const field of fields) {
    const own = result[field.key]
    if (field.kind === 'object' && isObject(own)) {
      result[field.key] = withoutCleared(field.fields ?? [], own)
    } else if (isAbsent(field, own)) {
      delete result[field.key]
    }
  }
  return result
}

/** JSON Schema calls a property present when it has a value. An empty text counts as no value. */
const present = (value: unknown): boolean => value !== undefined && value !== null && value !== ''

/** The value at a dotted path. */
function valueAt(model: unknown, path: string): unknown {
  let value = model
  for (const key of path.split('.')) {
    value = isObject(value) || isArray(value) ? (value as SchemaObject)[key] : undefined
  }
  return value
}

/** The effect of the rule of a field on the current value of the root: `hidden`, and `disabled`. */
function ruleOf(field: FieldDescriptor, root: unknown): { hidden: boolean; disabled: boolean } {
  const rule = field.rule
  if (!rule) return { hidden: false, disabled: false }
  const on = matches(rule.when.schema, valueAt(root, rule.when.path))
  return {
    hidden: (rule.effect === 'hide' && on) || (rule.effect === 'show' && !on),
    disabled: (rule.effect === 'disable' && on) || (rule.effect === 'enable' && !on),
  }
}

/** The required keys and the extra fields of the active parts of the logic, for a value. */
function activeParts(
  fields: readonly FieldDescriptor[],
  logic: FieldLogic | undefined,
  value: unknown,
) {
  const required = new Set(fields.filter(f => f.required).map(f => f.key))
  const extra: FieldDescriptor[] = []
  const apply = (part: LogicPart) => {
    part.required.forEach(key => required.add(key))
    extra.push(...part.fields)
  }
  const conditions = logic?.conditions ?? []
  const tested = conditions.length > 0 ? withoutCleared(fields, value) : value
  for (const condition of conditions) {
    apply(matches(condition.test, tested) ? condition.then : condition.else)
  }
  for (const dependent of logic?.dependents ?? []) {
    if (isObject(value) && present(value[dependent.key])) apply(dependent.part)
  }
  return { required, extra }
}

/**
 * The fields that render for the current value of an object: its own fields and the fields that
 * its active logic adds, with the required marks of that logic, less the fields that a rule
 * hides. `value` is the object; `root` is the model of the form, for the paths of rules.
 */
export function activeFields(
  fields: readonly FieldDescriptor[],
  logic: FieldLogic | undefined,
  value: unknown,
  root: unknown,
): FieldDescriptor[] {
  const { required, extra } = activeParts(fields, logic, value)
  const seen = new Set<string>()
  const result: FieldDescriptor[] = []
  for (const field of [...fields, ...extra]) {
    if (seen.has(field.key)) continue
    seen.add(field.key)
    const { hidden, disabled } = ruleOf(field, root)
    if (hidden) continue
    const isRequired = required.has(field.key)
    const same = isRequired === field.required && disabled === Boolean(field.disabled)
    result.push(same ? field : { ...field, required: isRequired, disabled })
  }
  return result
}

/**
 * The fields of a JSON Schema, as a form renders them: one descriptor for each property, with
 * its label, its control names and its child fields. Local `$ref` and `allOf` resolve.
 */
export function fieldsOf(schema: object, options: FieldsOfOptions = {}): FieldDescriptor[] {
  const root = schema as SchemaObject
  return describe({ root, hints: options.hints ?? {} }, resolveSchema(root, root), '')
}
