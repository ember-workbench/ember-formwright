import Component from '@glimmer/component'
import { tracked } from '@glimmer/tracking'
import { hash } from '@ember/helper'
import { get } from '@ember/object'
import { modifier } from 'ember-modifier'
import type Owner from '@ember/owner'
import type { ComponentLike } from '@glint/template'
import { isObject, isPlainObject, isString } from '@sindresorhus/is'
import { lookupControl, translate } from '@ember-formwright/ember'
import {
  activeFields,
  branchControls,
  devWarn,
  fieldsOf,
  logicOf,
  matches,
  pickControl,
  type Branch,
  type FieldDescriptor,
  type FieldHints,
  type FieldLogic,
} from './fields.ts'
import { messages } from './messages.ts'
import { defaultsOf, fillContainers } from './model.ts'

/** A component of the yielded form whose args the schema decides at runtime. */
type Loose = ComponentLike<{ Args: Record<string, unknown>; Blocks: { default: [any] } }>

/** What `<Form as |f|>` yields, as SchemaFields uses it. */
export interface FormParts {
  Field: unknown
  Form: unknown
  List: unknown
  state: { model: object }
}

const NO_HINTS: FieldHints = {}
const cache = new WeakMap<object, WeakMap<FieldHints, readonly FieldDescriptor[]>>()

/** `fieldsOf`, once for each schema and hints object. */
function cachedFields(schema: object, hints: FieldHints = NO_HINTS): readonly FieldDescriptor[] {
  let byHints = cache.get(schema)
  if (!byHints) cache.set(schema, (byHints = new WeakMap()))
  let fields = byHints.get(hints)
  if (!fields) byHints.set(hints, (fields = fieldsOf(schema, { hints })))
  return fields
}

const logicCache = new WeakMap<object, WeakMap<FieldHints, FieldLogic>>()

/** `logicOf`, once for each schema and hints object. */
function cachedLogic(schema: object, hints: FieldHints = NO_HINTS): FieldLogic {
  let byHints = logicCache.get(schema)
  if (!byHints) logicCache.set(schema, (byHints = new WeakMap()))
  let logic = byHints.get(hints)
  if (!logic) byHints.set(hints, (logic = logicOf(schema, { hints })))
  return logic
}

/** The descriptor of the discriminator of a choice: a choice field of the branch titles. */
const discriminators = new WeakMap<FieldDescriptor, FieldDescriptor>()
function discriminatorField(field: FieldDescriptor): FieldDescriptor {
  let descriptor = discriminators.get(field)
  if (!descriptor) {
    const key = field.discriminator!
    const branches = field.branches ?? []
    descriptor = {
      key,
      path: `${field.path}.${key}`,
      kind: 'field',
      schema: {},
      label: field.label,
      required: true,
      controls: branches.length <= 4 ? ['radio', 'select'] : ['select', 'native-select'],
      options: branches.map(b => ({ value: b.value, label: b.title })),
    }
    discriminators.set(field, descriptor)
  }
  return descriptor
}

interface BranchPickerSignature {
  Args: {
    path: string
    branches?: readonly Branch[] | undefined
    selected: number
    onSelect: (index: number) => void
  }
}

/** Picks the branch of a `oneOf` or `anyOf` with no discriminator, with a control of the map. */
class BranchPicker extends Component<BranchPickerSignature> {
  get Control(): Loose {
    return lookupControl(pickControl(branchControls(this.branches.length))) as Loose
  }

  get branches(): readonly Branch[] {
    return this.args.branches ?? []
  }

  get name(): string {
    return `fw-branch-${this.args.path}`
  }

  get label(): string {
    return translate(this, messages.branch)
  }

  get options(): { value: number; label: string }[] {
    return this.branches.map((branch, index) => ({ value: index, label: branch.title }))
  }

  select = (value: unknown): void => this.args.onSelect(Number(value))

  <template>
    <fieldset class="fw-field fw-group" data-test-fw-branch={{@path}}>
      <legend class="fw-label">{{this.label}}</legend>
      <div class="fw-control-area">
        <this.Control
          @id={{this.name}}
          @name={{this.name}}
          @type="radio"
          @value={{@selected}}
          @onChange={{this.select}}
          @options={{this.options}}
          @storeKey={{true}}
          @label={{this.label}}
        />
      </div>
    </fieldset>
  </template>
}

/** The keys of an object that its fields and its logic read. */
function watchedKeys(fields: readonly FieldDescriptor[], logic?: FieldLogic): Set<string> {
  const keys = new Set(fields.map(f => f.key))
  const parts = [
    ...(logic?.conditions ?? []).flatMap(c => [c.then, c.else]),
    ...(logic?.dependents ?? []).map(d => d.part),
  ]
  parts.forEach(part => part.fields.forEach(f => keys.add(f.key)))
  logic?.dependents.forEach(d => keys.add(d.key))
  return keys
}

/** Reads each value that a condition tests with `get`, also in nested objects. */
function watchTest(test: unknown, value: unknown): void {
  if (!isPlainObject(test) || !isObject(value)) return
  const properties = isPlainObject(test['properties']) ? test['properties'] : {}
  for (const [key, child] of Object.entries(properties)) watchTest(child, get(value, key))
  for (const key of [test['required']].flat()) if (isString(key)) get(value, key)
  for (const part of COMBINED.flatMap(keyword => test[keyword])) watchTest(part, value)
}

/** The keywords that test the same value with more schemas. */
const COMBINED = ['allOf', 'anyOf', 'oneOf', 'not'] as const

/** The paths, from the root of the model, that the rules of these fields read. */
function rulePaths(fields: readonly FieldDescriptor[], logic?: FieldLogic): Set<string> {
  const all = [
    ...fields,
    ...(logic?.conditions ?? []).flatMap(c => [...c.then.fields, ...c.else.fields]),
    ...(logic?.dependents ?? []).flatMap(d => d.part.fields),
  ]
  return new Set(all.flatMap(f => (f.rule ? [f.rule.when.path] : [])))
}

const CHOICES = new Set([
  'radio',
  'select',
  'native-select',
  'combobox',
  'checkbox-group',
  'toggle-group',
])

/** The overrides of one schema form: block fields by path, and the place where each one renders. */
export class Overrides {
  @tracked private claimed = new Set<string>()
  @tracked private targets = new Map<string, Element>()
  // Untracked copies: a read of a tracked value before its write in one render is an error.
  private readonly paths = new Set<string>()
  private readonly slots = new Map<string, Element>()

  readonly root: FormParts
  private readonly fields: () => readonly FieldDescriptor[]

  constructor(root: FormParts, fields: () => readonly FieldDescriptor[]) {
    this.root = root
    this.fields = fields
  }

  /** The paths of the generated fields, outside lists. A block field for any other path warns. */
  get known(): Set<string> {
    const known = new Set<string>()
    const walk = (list: readonly FieldDescriptor[]) => {
      for (const field of list) {
        known.add(field.path)
        if (field.kind === 'object') walk(field.fields ?? [])
      }
    }
    walk(this.fields())
    return known
  }

  /** A block field takes the place of the generated field at `path`. */
  claim(path: string): void {
    this.claimed = new Set(this.paths.add(path))
  }

  /** The generated field at `path` renders again. */
  release(path: string): void {
    this.paths.delete(path)
    this.claimed = new Set(this.paths)
  }

  /** Whether a block field replaces the field at `path`. */
  has = (path: string): boolean => this.claimed.has(path)

  /** The element where the block field for `path` renders. */
  target = (path: string): Element | undefined => this.targets.get(path)

  /** The place of a replaced field: the block field renders into it. */
  slot = modifier((element: Element, [path]: [string]) => {
    this.targets = new Map(this.slots.set(path, element))
    return () => {
      this.slots.delete(path)
      this.targets = new Map(this.slots)
    }
  })
}

/** The args of a block field, `<s.Field @for>`: the args of a Formwright field that it passes on. */
export interface OverrideArgs {
  for: string
  label?: string
  hint?: string
  placeholder?: string
  required?: boolean
  control?: unknown
  options?: readonly unknown[]
  storeKey?: boolean
  optionKey?: unknown
  optionLabel?: unknown
  format?: unknown
}

interface OverrideSignature {
  Args: OverrideArgs & { overrides: Overrides }
}

/**
 * `<s.Field @for="address">`: replaces the generated field at that path. It renders a Formwright
 * field of the root form, in the place of the generated one. The other fields stay as they are.
 */
class Override extends Component<OverrideSignature> {
  constructor(owner: Owner, args: OverrideSignature['Args']) {
    super(owner, args)
    if (!args.overrides.known.has(args.for)) {
      devWarn(`SchemaForm: no property '${args.for}' in the schema`)
    }
    args.overrides.claim(args.for)
  }

  get Field(): Loose {
    return this.args.overrides.root.Field as Loose
  }

  willDestroy(): void {
    super.willDestroy()
    this.args.overrides.release(this.args.for)
  }

  <template>
    {{#let (@overrides.target @for) as |target|}}
      {{#if target}}
        {{#in-element target insertBefore=null}}
          <this.Field
            @for={{@for}}
            @label={{@label}}
            @hint={{@hint}}
            @placeholder={{@placeholder}}
            @required={{@required}}
            @control={{@control}}
            @options={{@options}}
            @storeKey={{@storeKey}}
            @optionKey={{@optionKey}}
            @optionLabel={{@optionLabel}}
            @format={{@format}}
          />
        {{/in-element}}
      {{/if}}
    {{/let}}
  </template>
}

/** The signature of `<SchemaFields>`. */
export interface SchemaFieldsSignature {
  Args: {
    /** The form to render into: what `<Form as |f|>` yields. */
    form: FormParts
    /** The JSON Schema. With `@fields`, the schema is not read. */
    schema?: object
    /** Hints by path. They win over `x-formwright`. */
    hints?: FieldHints
    /** Set by a parent SchemaFields; do not pass them yourself. */
    fields?: readonly FieldDescriptor[]
    logic?: FieldLogic
    overrides?: Overrides
  }
  Blocks: { default: [{ Field: ComponentLike<{ Args: OverrideArgs }> }] }
}

/**
 * The fields of a JSON Schema, inside a form that the app owns. A leaf gets the control of its
 * type, an object a nested form, an array of objects an `f.List`. A block field (`s.Field`)
 * replaces the field at its path.
 */
export default class SchemaFields extends Component<SchemaFieldsSignature> {
  readonly overrides: Overrides

  constructor(owner: Owner, args: SchemaFieldsSignature['Args']) {
    super(owner, args)
    this.overrides = args.overrides ?? new Overrides(args.form, () => this.fields)
    if (!args.fields) fillContainers(args.form.state.model, this.fields)
  }

  /** The fields of the schema. It reads the schema again only when `@schema` or `@hints` change. */
  get fields(): readonly FieldDescriptor[] {
    return this.args.fields ?? cachedFields(this.args.schema ?? {}, this.args.hints)
  }

  /** The logic of the object that these fields edit. */
  get logic(): FieldLogic | undefined {
    if (this.args.fields) return this.args.logic
    return cachedLogic(this.args.schema ?? {}, this.args.hints)
  }

  /** The fields that render now: the logic and the rules follow the values of the model. */
  get active(): FieldDescriptor[] {
    const model = this.args.form.state.model
    const root = this.overrides.root.state.model
    // Read each value that the logic and the rules test with `get`, so a change re-renders.
    for (const key of watchedKeys(this.fields, this.logic)) get(model, key)
    for (const condition of this.logic?.conditions ?? []) watchTest(condition.test, model)
    for (const path of rulePaths(this.fields, this.logic)) get(root, path)
    const shown = activeFields(this.fields, this.logic, model, root)
    // A list item, a branch or the logic can bring an object or a list that the model does not have.
    fillContainers(model, shown)
    return shown
  }

  /** The branch that the user picked, by path, for choices with no discriminator. */
  @tracked picked = new Map<string, number>()

  /** The branch of a choice: the one the user picked, else the first that the value matches. */
  branchOf = (field: FieldDescriptor): Branch | undefined => {
    const branches = field.branches ?? []
    const value = this.modelOf(field.key)
    if (field.discriminator) {
      const kind = isObject(value) ? get(value, field.discriminator) : undefined
      return branches.find(b => b.value === kind)
    }
    return branches[this.branchIndex(field)]
  }

  branchIndex = (field: FieldDescriptor): number => {
    const picked = this.picked.get(field.path)
    if (picked !== undefined) return picked
    const value = this.modelOf(field.key)
    const index = (field.branches ?? []).findIndex(b => matches(b.schema, value))
    return index === -1 ? 0 : index
  }

  pick = (field: FieldDescriptor) => (index: number) => {
    this.picked = new Map(this.picked).set(field.path, index)
  }

  /** The fields of a choice: the discriminator, then the fields of the branch of the value. */
  choiceFields = (field: FieldDescriptor): readonly FieldDescriptor[] => {
    const branch = this.branchOf(field)
    const own = branch?.fields ?? []
    return field.discriminator ? [discriminatorField(field), ...own] : own
  }

  choiceLogic = (field: FieldDescriptor): FieldLogic | undefined => this.branchOf(field)?.logic

  get Field(): Loose {
    return this.args.form.Field as Loose
  }

  get NestedForm(): Loose {
    return this.args.form.Form as Loose
  }

  get List(): Loose {
    return this.args.form.List as Loose
  }

  modelOf = (key: string): unknown => get(this.args.form.state.model, key)

  controlOf = (field: FieldDescriptor): string => pickControl(field.controls)

  isChoice = (field: FieldDescriptor): boolean => CHOICES.has(this.controlOf(field))

  optionsOf = (field: FieldDescriptor): readonly unknown[] | undefined =>
    this.isChoice(field) ? field.options : undefined

  storeKeyOf = (field: FieldDescriptor): boolean | undefined =>
    this.isChoice(field) && field.options ? true : undefined

  isKind = (field: FieldDescriptor, kind: FieldDescriptor['kind']): boolean => field.kind === kind

  /** A new item for a list: the defaults of its fields. */
  addFor = (field: FieldDescriptor) => () => {
    const item: Record<string, unknown> = {}
    for (const child of field.fields ?? []) {
      const value = child.schema['default']
      if (child.kind === 'list') item[child.key] = []
      else if (child.kind === 'object') item[child.key] = {}
      else if (value !== undefined) item[child.key] = value
    }
    return item
  }

  <template>
    {{yield (hash Field=(component Override overrides=this.overrides))}}
    {{#each this.active key="path" as |field|}}
      {{#if (this.overrides.has field.path)}}
        <div
          class="fw-schema-slot"
          data-test-fw-schema-slot={{field.path}}
          {{this.overrides.slot field.path}}
        ></div>
      {{else if (this.isKind field "object")}}
        <this.NestedForm
          @model={{this.modelOf field.key}}
          @name={{field.key}}
          @scope={{field.key}}
          @legend={{field.label}}
          as |sub|
        >
          <SchemaFields
            @form={{sub}}
            @fields={{field.fields}}
            @logic={{field.logic}}
            @overrides={{this.overrides}}
          />
        </this.NestedForm>
      {{else if (this.isKind field "choice")}}
        <this.NestedForm
          @model={{this.modelOf field.key}}
          @name={{field.key}}
          @scope={{field.key}}
          @legend={{field.label}}
          as |sub|
        >
          {{#unless field.discriminator}}
            <BranchPicker
              @path={{field.path}}
              @branches={{field.branches}}
              @selected={{this.branchIndex field}}
              @onSelect={{this.pick field}}
            />
          {{/unless}}
          <SchemaFields
            @form={{sub}}
            @fields={{this.choiceFields field}}
            @logic={{this.choiceLogic field}}
            @overrides={{this.overrides}}
          />
        </this.NestedForm>
      {{else if (this.isKind field "list")}}
        <this.List @for={{field.key}} @add={{this.addFor field}} @legend={{field.label}} as |l|>
          <l.Item as |item|>
            <SchemaFields
              @form={{item}}
              @fields={{field.fields}}
              @logic={{field.logic}}
              @overrides={{this.overrides}}
            />
            <item.MoveUp />
            <item.MoveDown />
            <item.Remove />
          </l.Item>
          <l.Add />
        </this.List>
      {{else}}
        <this.Field
          @for={{field.key}}
          @label={{field.label}}
          @hint={{field.hint}}
          @placeholder={{field.placeholder}}
          @required={{field.required}}
          @control={{this.controlOf field}}
          @options={{this.optionsOf field}}
          @storeKey={{this.storeKeyOf field}}
          @disabled={{field.disabled}}
        />
      {{/if}}
    {{/each}}
  </template>
}
