import { isFunction } from '@sindresorhus/is'
import Component from '@glimmer/component'
import type Owner from '@ember/owner'
import { tracked } from '@glimmer/tracking'
import { hash } from '@ember/helper'
import { on } from '@ember/modifier'
import { waitForPromise } from '@ember/test-waiters'
import { modifier } from 'ember-modifier'
import { machine } from '@switchyard-ts/ember'
import type { ComponentLike, WithBoundArgs } from '@glint/template'
import { getDefaultAdapter, type ModelAdapter } from '../adapter.ts'
import {
  runValidator,
  hasErrors,
  noErrors,
  type AnyErrorMap,
  type ErrorMap,
  type Validator,
} from '../validation.ts'
import type { Path, PathValue } from '../path.ts'
import type { FieldLayout } from '../layout.ts'
import Field, { type ControlFor, type FieldArgs, type FieldSignature } from './field.gts'
import Button from './button.gts'
import Errors from './errors.gts'
import List, { type BoundList } from './list.gts'
import { translate } from '../i18n.ts'
import { messages } from '../messages.ts'
import { FormMachine, FormStatus, Submission, Validity } from '../machines.ts'
import { IdempotencyError, SubmissionKey, type SaveContext } from '../idempotency.ts'

/** What `<Form as |f|>` exposes as `f.state`. */
export interface FormState<M extends object = object> {
  readonly model: M
  readonly status: FormStatus
  readonly isDirty: boolean
  readonly isSubmitting: boolean
  readonly isValid: boolean
  readonly errors: ErrorMap<M>
  /**
   * The Idempotency-Key that the next save sends again: set after a failed save, and
   * `undefined` before the first save and after a success, a reset or a change.
   */
  readonly idempotencyKey: string | undefined
  submit(): Promise<void>
  reset(): Promise<void>
  validate(): Promise<boolean>
}

export interface FormSignature<M extends object = object> {
  Element: HTMLFormElement | HTMLFieldSetElement
  Args: {
    model: M
    /** Names the form for selectors and harnesses: data-test-fw-form="<name>". Default "form". */
    name?: string
    /** Typed against @model; M is inferred from @model alone. */
    adapter?: ModelAdapter<NoInfer<M>>
    validator?: Validator<M>
    /**
     * Persists the model. Default: the adapter's save (POJOs: `model.save()` if present).
     * The context has the Idempotency-Key of the save.
     */
    onSubmit?: (model: M, context: SaveContext) => unknown
    /** Return false (or a promise of false) to cancel a valid submit, e.g. after a confirm. */
    willSubmit?: (model: M) => boolean | Promise<boolean>
    didSubmit?: (model: M) => void
    /** Called when saving throws. Without it the error is rethrown. */
    failedSubmit?: (error: unknown) => void
    /** Called when validation stops a submit. */
    didNotSubmit?: (errors: ErrorMap<M>) => void
    willReset?: (model: M) => boolean | Promise<boolean>
    didReset?: (model: M) => void
    /** Called after each value is written to the model. */
    onChange?: <P extends Path<M>>(path: P, value: PathValue<M, P>, model: M) => void
    disabled?: boolean
    readonly?: boolean
    /** Fields show their value and switch to the control when clicked. */
    inline?: boolean
    /** With @inline: edit in a popover anchored to the value. */
    callout?: boolean
    /** Changes wait for an explicit commit (✓) or cancel (✕). */
    requireConfirm?: boolean
    /** Submit after every committed change. */
    autoSubmit?: boolean
    /** Roll back unsaved changes when the form is torn down. Default true. */
    resetOnDestroy?: boolean
    /**
     * How fields arrange their label, hint, control and errors: a registered name or a
     * component. Nested forms inherit it; a field can override it. Default: `setDefaultLayout`.
     */
    layout?: string | FieldLayout
    /** Nested forms only: the fieldset's legend. */
    legend?: string
    /** Set by `f.Form`; don't pass it yourself. */
    parent?: Form<any>
    /**
     * Set by `f.List` on each item: the path of this form's model in the parent's model
     * (`lines.1`). Errors of the parent at `<scope>.<path>` show on this form's fields.
     */
    scope?: string
  }
  Blocks: {
    default: [
      {
        Field: BoundField<M>
        Form: NestedForm
        List: BoundList<M>
        Submit: WithBoundArgs<typeof Button, 'kind' | 'busy' | 'text'>
        Reset: WithBoundArgs<typeof Button, 'kind' | 'onClick' | 'text'>
        Button: typeof Button
        Errors: WithBoundArgs<typeof Errors, 'errors'>
        state: FormState<M>
      },
    ]
  }
}

/**
 * `f.Form`: a Form bound to its parent. Generic like Form itself, so each nested form infers
 * its own model from `@model` and its fields are checked against it. A part of a loosely typed
 * model (a changeset's `cs.address` is `unknown`) gets a loosely typed form.
 */
export type NestedForm = abstract new <N>(...args: any) => InstanceType<
  ComponentLike<{
    Element: FormSignature<ObjectOr<N>>['Element']
    Args: Omit<FormSignature<ObjectOr<N>>['Args'], 'parent' | 'model'> & { model: N }
    Blocks: FormSignature<ObjectOr<N>>['Blocks']
  }>
>

type ObjectOr<N> = [N] extends [object] ? N : object

/**
 * `f.Field`: a Field bound to its form. Generic over the path and the control, so each
 * field's value, `@format` and block `value` take the type at its `@for`, its `@control` must
 * fit that type, and it takes the args its control does.
 */
export type BoundField<M extends object> = abstract new <
  P extends Path<M>,
  C extends ControlFor<PathValue<M, P>> = Extract<'input', ControlFor<PathValue<M, P>>>,
  S extends boolean = false,
>(
  ...args: any
) => InstanceType<
  ComponentLike<{
    Element: FieldSignature<M, P, C, S>['Element']
    Args: FieldArgs<M, P, C, S>
    Blocks: FieldSignature<M, P, C, S>['Blocks']
  }>
>

/** What registers a path with a form: a field, or a list for its array. */
export interface Registrant {
  readonly path: string
  /** Drops any value the registrant holds and has not committed. */
  discard(): void
}

/**
 * `{{component}}` drops a component's type parameters, so the bound nested form is restated
 * as the generic `NestedForm` it is at runtime.
 */
const asNestedForm = (form: unknown) => form as NestedForm

function same(a: unknown, b: unknown): boolean {
  if (Array.isArray(a) && Array.isArray(b)) {
    return a.length === b.length && a.every((v, i) => same(v, b[i]))
  }
  return Object.is(a, b)
}

/** Arrays are copied so in-place mutation still reads as a change. */
function snapshotOf(value: unknown) {
  return Array.isArray(value) ? [...value] : value
}

export default class Form<M extends object = object>
  extends Component<FormSignature<M>>
  implements FormState<M>
{
  /** The result of the last validation, and the model that it is for. */
  @tracked private validated?: { model: M; errors: ErrorMap<M> }
  /** The submit's state machine: only a root form has one; a nested form shares its root's. */
  lifecycle?: FormMachine
  /**
   * Not tracked: fields and nested forms register while the form renders, and writing
   * tracked state there trips Ember's backtracking assertion. `version` is bumped instead:
   * right after a render that registered something, on removal, and on save.
   */
  fields: Registrant[] = []
  children: Form<any>[] = []
  @tracked version = 0
  /**
   * The values fields started with (or were last saved with), by path, per model: when the
   * same form is reused for another `@model`, it gets its own baseline instead of the old one.
   */
  baselines = new WeakMap<object, Map<string, unknown>>()
  /** The submit in progress; a second submit joins it instead of saving twice. */
  inFlight: Promise<void> | null = null
  /** An auto-submit arrived while saving: save again once the current save finishes. */
  resubmit = false
  validationRun = 0
  element?: HTMLElement
  /** The Idempotency-Key of this form's saves. Each form of a tree has its own. */
  key = new SubmissionKey()
  /** The last save got a key-reused problem: f.Errors shows a message. */
  @tracked keyReused?: boolean

  constructor(owner: Owner, args: FormSignature<M>['Args']) {
    super(owner, args)
    if (args.parent) args.parent.adopt(this)
    else this.lifecycle = machine(this, new FormMachine())
  }

  get model(): M {
    return this.args.model
  }

  /** The errors of the last validation. They are not for another `@model` that the form gets. */
  get errors(): ErrorMap<M> {
    return this.validated?.model === this.model ? this.validated.errors : noErrors()
  }

  set errors(errors: ErrorMap<M>) {
    this.validated = { model: this.model, errors }
  }

  get name(): string {
    return this.args.name ?? 'form'
  }

  /** Dotted path from the root form, used in data-test-fw-path. */
  get path(): string {
    return this.args.parent ? `${this.args.parent.path}.${this.name}` : this.name
  }

  get root(): Form<any> {
    return this.args.parent ? this.args.parent.root : this
  }

  /** The root form's machine. */
  get submitMachine(): FormMachine {
    return this.root.lifecycle!
  }

  get isSubmitting(): boolean {
    return this.submitMachine.matches(Submission.Saving)
  }

  get idempotencyKey(): string | undefined {
    return this.key.current
  }

  /** After a failed submit, every change revalidates so errors clear as they're fixed. */
  get hasFailedSubmit(): boolean {
    return this.submitMachine.matches(Validity.Failed)
  }

  get adapter(): ModelAdapter<M> {
    return (this.args.adapter ??
      this.args.parent?.adapter ??
      getDefaultAdapter()) as ModelAdapter<M>
  }

  get disabled(): boolean {
    return Boolean(this.args.disabled || this.args.parent?.disabled)
  }

  get readonly(): boolean {
    return Boolean(this.args.readonly || this.args.parent?.readonly)
  }

  get inline(): boolean {
    return Boolean(this.args.inline ?? this.args.parent?.inline)
  }

  get callout(): boolean {
    return Boolean(this.args.callout ?? this.args.parent?.callout)
  }

  /** Undefined when neither this form nor a parent sets one: fields use the default. */
  get layout(): string | FieldLayout | undefined {
    return this.args.layout ?? this.args.parent?.layout
  }

  get requireConfirm(): boolean {
    return Boolean(this.args.requireConfirm ?? this.args.parent?.requireConfirm)
  }

  get isDirty(): boolean {
    void this.version
    return this.fields.some(f => this.isFieldDirty(f.path)) || this.children.some(c => c.isDirty)
  }

  /** A nested form shares its root's submit, so it reports the root's submitting and failed state. */
  get status(): FormStatus {
    if (this.isSubmitting) return FormStatus.Submitting
    if (this.hasFailedSubmit && !this.isValid) return FormStatus.Invalid
    return this.isDirty ? FormStatus.Dirty : FormStatus.Clean
  }

  get isValid(): boolean {
    void this.version
    return !hasErrors(this.errors) && this.children.every(c => c.isValid)
  }

  /** Not a getter: it creates the map on first use. */
  baselineOf(): Map<string, unknown> {
    let baseline = this.baselines.get(this.model)
    if (!baseline) this.baselines.set(this.model, (baseline = new Map()))
    return baseline
  }

  /** Form-level errors, plus any error no field of this form can show, so none is silent. */
  get formErrors(): string[] {
    void this.version
    const orphans = Object.entries(this.errors as AnyErrorMap)
      .filter(([path]) => path !== '' && !this.shows(path))
      .flatMap(([, messages]) => messages ?? [])
    const keyReused = this.keyReused ? [translate(this, messages.keyReused)] : []
    return [...this.errorsFor(''), ...orphans, ...keyReused]
  }

  // ---- fields --------------------------------------------------------------------------

  /** The value at a path, typed by the model. */
  read<P extends Path<M>>(path: P): PathValue<M, P> {
    // Adapters read any string path; the path's type is what the model says is there.
    return this.readAt(path) as PathValue<M, P>
  }

  /** Untyped read, for paths the form tracks internally (baselines). */
  readAt(path: string): unknown {
    return this.adapter.get(this.model, path)
  }

  /** `''` for form-level errors. A scoped form also shows its parent's errors at its paths. */
  errorsFor(path: Path<M> | ''): string[] {
    const found = (this.errors as AnyErrorMap)[path]
    // A path can have the name of a member of `Object`, such as `constructor`.
    const own = isFunction(found) ? [] : (found ?? [])
    const scope = this.args.scope
    const inherited =
      scope !== undefined && path !== '' && this.args.parent
        ? this.args.parent.errorsFor(`${scope}.${path}`)
        : []
    return [...own, ...(this.adapter.errorsFor?.(this.model, path) ?? []), ...inherited]
  }

  /** A field of this form, or of a scoped form nested in it, shows the errors at `path`. */
  shows(path: string): boolean {
    void this.version
    if (this.fields.some(f => f.path === path)) return true
    return this.children.some(child => {
      const scope = child.args.scope
      return (
        scope !== undefined &&
        path.startsWith(`${scope}.`) &&
        child.shows(path.slice(scope.length + 1))
      )
    })
  }

  isFieldDirty(path: string): boolean {
    void this.version
    const baseline = this.baselineOf()
    if (!baseline.has(path)) {
      // First read for this model (e.g. @model just changed): what it holds now is clean.
      baseline.set(path, snapshotOf(this.readAt(path)))
      return false
    }
    return !same(baseline.get(path), this.readAt(path))
  }

  register(field: Registrant): void {
    if (!this.baselineOf().has(field.path))
      this.baselineOf().set(field.path, snapshotOf(this.readAt(field.path)))
    this.fields.push(field)
    this.invalidateSoon()
  }

  unregister(field: Registrant): void {
    this.fields = this.fields.filter(f => f !== field)
    this.version++
  }

  adopt(child: Form<any>): void {
    this.children.push(child)
    this.invalidateSoon()
  }

  pendingInvalidation = false

  /** Re-runs anything that read the field list before this render registered more fields. */
  invalidateSoon(): void {
    if (this.pendingInvalidation) return
    this.pendingInvalidation = true
    void waitForPromise(
      Promise.resolve().then(() => {
        this.pendingInvalidation = false
        if (!this.isDestroying) this.version++
      }),
    )
  }

  disown(child: Form<any>): void {
    this.children = this.children.filter(c => c !== child)
    this.version++
  }

  /** Writes a value to the model: the one way every control changes data. */
  commit<P extends Path<M>>(path: P, value: PathValue<M, P>): void {
    this.adapter.set(this.model, path, value)
    this.changed()
    this.args.onChange?.(path, value, this.model)
    if (this.hasFailedSubmit) void waitForPromise(this.root.validate())
    if (this.args.autoSubmit) void this.root.submitTree(true)
  }

  // ---- validation ----------------------------------------------------------------------

  async validate(): Promise<boolean> {
    const run = ++this.validationRun
    const model = this.model
    const [errors, ...children] = await Promise.all([
      runValidator(this.args.validator, model),
      ...this.children.map(c => c.validate()),
    ])
    // An older, slower validation finishing last must not overwrite a newer result.
    if (run === this.validationRun && !this.isDestroying) this.validated = { model, errors }
    return !hasErrors(errors) && children.every(Boolean)
  }

  async focusFirstInvalid(): Promise<void> {
    // Errors render on the next frame; then the invalid controls carry aria-invalid.
    await new Promise(resolve => requestAnimationFrame(resolve))
    this.element?.querySelector<HTMLElement>('[aria-invalid="true"]')?.focus()
  }

  // ---- submit / reset ------------------------------------------------------------------

  submit = (): Promise<void> => this.root.submitTree(false)

  reset = (): Promise<void> => waitForPromise(this.resetTree())

  submitTree(queue: boolean): Promise<void> {
    if (this.inFlight) {
      if (queue) this.resubmit = true
      return this.inFlight
    }
    // Registered with the test waiters once, here; callers share the same promise.
    this.inFlight = waitForPromise(
      this.runSubmit().finally(() => {
        this.inFlight = null
        if (this.resubmit && !this.isDestroying) {
          this.resubmit = false
          return this.submitTree(false)
        }
      }),
    )
    return this.inFlight
  }

  async runSubmit(): Promise<void> {
    const model = this.model
    const lifecycle = this.submitMachine

    lifecycle.submit()
    try {
      if (!(await this.validate())) {
        lifecycle.invalid()
        this.args.didNotSubmit?.(this.errors)
        await this.focusFirstInvalid()
        return
      }
      if (this.args.willSubmit && !(await this.args.willSubmit(model))) return lifecycle.cancel()
    } catch (error) {
      // A validator or @willSubmit that throws must not leave the next submit unhandled.
      if (lifecycle.matches(Submission.Validating)) lifecycle.cancel()
      throw error
    }

    lifecycle.save()
    try {
      await this.saveTree()
      lifecycle.saved()
    } catch (error) {
      lifecycle.failed()
      if (!this.args.failedSubmit) throw error
      this.args.failedSubmit(error)
    }
  }

  /** Breadth-first: a child saves after its parent, so it can rely on the parent's id. */
  async saveTree(): Promise<void> {
    const markSaved = [await this.save()]
    let level = this.children
    while (level.length) {
      const saved = await Promise.all(level.filter(c => c.needsSave).map(c => c.save()))
      for (const mark of saved) markSaved.push(mark)
      level = level.flatMap(c => c.children)
    }
    for (const mark of markSaved) mark()
  }

  get needsSave(): boolean {
    return this.isDirty || Boolean(this.adapter.needsSave?.(this.model))
  }

  /**
   * The data of this form changed, so its next save gets a new key. Each parent gets one too:
   * the save of a parent can send the data of a nested form.
   */
  changed(): void {
    this.key.drop()
    this.args.parent?.changed()
  }

  async save(): Promise<() => void> {
    this.keyReused = false
    const model = this.model
    const baseline = this.baselineOf()
    const submitted = new Map<string, unknown>()
    for (const path of baseline.keys()) submitted.set(path, snapshotOf(this.readAt(path)))
    const key = this.key
    // A save that does not read the key makes none, so it also works in a context that is not
    // secure (no crypto.randomUUID).
    const context: SaveContext = {
      get idempotencyKey() {
        return key.take()
      },
    }
    try {
      await (this.args.onSubmit
        ? this.args.onSubmit(model, context)
        : this.adapter.save?.(model, context))
    } catch (error) {
      // The server has the key with other data: a new key makes the next submit a new request.
      if (error instanceof IdempotencyError && error.status === 422) {
        this.key.drop()
        this.keyReused = true
      }
      // A nested form hears about its own failure; the root still stops and reports it.
      if (this.args.parent) this.args.failedSubmit?.(error)
      throw error
    }
    this.args.didSubmit?.(model)
    return () => {
      for (const [path, value] of submitted) baseline.set(path, value)
      this.key.drop()
      this.version++ // the baseline isn't tracked
    }
  }

  async resetTree(): Promise<void> {
    if (this.args.willReset && !(await this.args.willReset(this.model))) return
    this.rollback()
    this.args.didReset?.(this.model)
  }

  rollback(): void {
    if (this.adapter.rollback) {
      this.adapter.rollback(this.model)
    } else {
      for (const [path, value] of this.baselineOf()) {
        if (!same(value, this.readAt(path))) this.adapter.set(this.model, path, snapshotOf(value))
      }
    }
    for (const field of this.fields) field.discard()
    this.validated = undefined
    this.changed()
    this.keyReused = false
    this.lifecycle?.reset()
    this.children.forEach(c => c.rollback())
  }

  willDestroy(): void {
    super.willDestroy()
    if ((this.args.resetOnDestroy ?? true) && this.isDirty) this.rollback()
    this.args.parent?.disown(this)
  }

  // ---- template ------------------------------------------------------------------------

  /** Restates the bound Field as generic over its path; `{{component}}` drops that. */
  bindField = (field: unknown) => field as BoundField<M>

  /** Restates the bound List as generic over its path; `{{component}}` drops that. */
  bindList = (list: unknown) => list as BoundList<M>

  capture = modifier((element: HTMLElement) => {
    this.element = element
  })

  onSubmit = (event: SubmitEvent) => {
    event.preventDefault()
    // Without @failedSubmit a save error rejects here, so it surfaces instead of vanishing.
    void this.submit()
  }

  <template>
    {{#if @parent}}
      <fieldset
        class="fw-form fw-form--nested"
        disabled={{this.disabled}}
        data-test-fw-form={{this.name}}
        data-status={{this.status.value}}
        ...attributes
        {{this.capture}}
      >
        {{#if @legend}}<legend class="fw-legend">{{@legend}}</legend>{{/if}}
        {{yield
          (hash
            Field=(this.bindField (component Field form=this))
            Form=(asNestedForm (component Form parent=this))
            List=(this.bindList (component List form=this))
            Submit=(component
              Button kind="submit" busy=this.isSubmitting text=(translate this messages.submit)
            )
            Reset=(component
              Button kind="reset" onClick=this.reset text=(translate this messages.reset)
            )
            Button=Button
            Errors=(component Errors errors=this.formErrors)
            state=this
          )
        }}
      </fieldset>
    {{else}}
      <form
        class="fw-form"
        novalidate
        data-test-fw-form={{this.name}}
        data-submitting={{if this.isSubmitting ""}}
        data-dirty={{if this.isDirty ""}}
        data-status={{this.status.value}}
        ...attributes
        {{this.capture}}
        {{on "submit" this.onSubmit}}
      >
        {{yield
          (hash
            Field=(this.bindField (component Field form=this))
            Form=(asNestedForm (component Form parent=this))
            List=(this.bindList (component List form=this))
            Submit=(component
              Button kind="submit" busy=this.isSubmitting text=(translate this messages.submit)
            )
            Reset=(component
              Button kind="reset" onClick=this.reset text=(translate this messages.reset)
            )
            Button=Button
            Errors=(component Errors errors=this.formErrors)
            state=this
          )
        }}
      </form>
    {{/if}}
  </template>
}
