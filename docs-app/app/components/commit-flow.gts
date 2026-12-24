import Component from '@glimmer/component'
import { tracked } from '@glimmer/tracking'
import { on } from '@ember/modifier'
import { Enum, is } from '@real-enums/core'
import { Button, ToggleGroup } from '@ember-joinery/ember'
import { FormStatus } from '@ember-formwright/ember'
import {
  FlowDrawing,
  FlowLanes,
  FlowMachine,
  type FlowLane,
  type FlowUi,
} from './commit-flow-parts.gts'

/** A field in a form, or an inline field. */
class Mode extends Enum {
  static Form = Mode.of('form')
  static Inline = Mode.of('inline')

  @is() declare isInline: boolean
}

/** The data layer under the form. `title` is the name on its button. */
class Layer extends Enum {
  constructor(
    value: string,
    readonly title: string,
  ) {
    super(value)
  }

  static Default = Layer.of('default', 'Default')
  static WarpDrive = Layer.of('warp-drive', 'WarpDrive')
  static Changeset = Layer.of('changeset', 'ember-changeset')

  @is() declare isDefault: boolean

  /** The value, typed as one of the members' values, to index a `ByLayer`. */
  get key(): LayerKey {
    return this.value as LayerKey
  }
}

/** What the walk-through shows. `title` is the name on its button. */
class Scenario extends Enum {
  constructor(
    value: string,
    readonly title: string,
  ) {
    super(value)
  }

  static Commit = Scenario.of('commit', 'Save')
  static Rollback = Scenario.of('rollback', 'Roll back')
  static Invalid = Scenario.of('invalid', 'Invalid')
  static Failed = Scenario.of('failed', 'Save fails')
}

/** Where the value can be: a lane of the diagram. */
class Lane extends Enum {
  static Field = Lane.of('field')
  static Draft = Lane.of('draft')
  static Pending = Lane.of('pending')
  static Saved = Lane.of('saved')

  @is() declare isPending: boolean

  /** The value, typed as one of the members' values, to index a `ByLane`. */
  get key(): LaneKey {
    return this.value as LaneKey
  }
}

/** The button of the drawn form that a step presses. */
class Press extends Enum {
  static Submit = Press.of('submit')
  static Reset = Press.of('reset')
  static Commit = Press.of('commit')
  static Cancel = Press.of('cancel')

  @is() declare isSubmit: boolean
  @is() declare isReset: boolean
  @is() declare isCommit: boolean
  @is() declare isCancel: boolean
}

const MODES: Mode[] = Mode.values
const LAYERS: Layer[] = Layer.values
const SCENARIOS: Scenario[] = Scenario.values

type LayerKey =
  typeof Layer.Default.value | typeof Layer.WarpDrive.value | typeof Layer.Changeset.value
type LaneKey =
  | typeof Lane.Field.value
  | typeof Lane.Draft.value
  | typeof Lane.Pending.value
  | typeof Lane.Saved.value
/** A text for each data layer, by the value of the layer. */
type ByLayer = Record<LayerKey, string>
/** A value for each lane, by the value of the lane. */
type ByLane = Partial<Record<LaneKey, string>>

/** One moment of the walk-through: where the value is, what the form's status is, what the UI shows. */
interface Step {
  action: string
  /** `f.state.status` after this step. */
  status: FormStatus
  /** Where the value is; a missing lane is empty. */
  values: ByLane
  /** The lanes a value just moved between, for the arrow. */
  from?: Lane
  to?: Lane
  /** What the drawn controls show. */
  ui: {
    text: string
    editing?: boolean
    typing?: boolean
    press?: Press
    busy?: boolean
    error?: Partial<ByLayer>
  }
  caption: ByLayer
}

const OLD = 'Ada'
const NEW = 'Grace'
/** How an empty value shows in a lane. */
const BLANK = '“”'
const REQUIRED = 'Name is required'

const shown = (value: string) => (value === '' ? BLANK : value)
const same = (text: string): ByLayer => ({
  default: text,
  'warp-drive': text,
  changeset: text,
})

const start: Step = {
  action: 'Start',
  status: FormStatus.Clean,
  values: { field: OLD, saved: OLD },
  ui: { text: OLD },
  caption: {
    default: `The field reads ${OLD} from the model, and the form records it as the field's baseline.`,
    'warp-drive': `The field reads the record's saved name, ${OLD}, and records it as its baseline.`,
    changeset: `The field reads ${OLD} through the changeset, which has no changes yet.`,
  },
}

function writes(value: string): ByLayer {
  return {
    default: `The adapter writes set(model, 'name', '${value}'). The model changes at once and differs from its baseline, so the form is dirty.`,
    'warp-drive': `The adapter writes record.name = '${value}'. The record is dirty, and anything else showing it already sees the change.`,
    changeset: `The adapter writes changeset.set('name', '${value}'). The model underneath still says ${OLD}; the form is dirty.`,
  }
}

/** A form field writes through the adapter as you type. */
const type = (value: string): Step => ({
  action: `Type “${value}”`,
  status: FormStatus.Dirty,
  values: { field: shown(value), pending: shown(value), saved: OLD },
  from: Lane.Field,
  to: Lane.Pending,
  ui: { text: value, typing: true },
  caption: writes(value),
})

/** An inline field keeps its own draft; nothing is written. */
const draft = (value: string): Step => ({
  action: `Click ${OLD}, type “${value}”`,
  status: FormStatus.Clean,
  values: { field: shown(value), draft: shown(value), saved: OLD },
  from: Lane.Field,
  to: Lane.Draft,
  ui: { text: value, editing: true, typing: true },
  caption: {
    default: `Inline, the field keeps a draft. Nothing reaches the model, so the form is still clean.`,
    'warp-drive': `Inline, the field keeps a draft. Nothing reaches the record, so the form is still clean.`,
    changeset: `Inline, the field keeps a draft. Nothing reaches the changeset, so the form is still clean.`,
  },
})

const commit = (value: string): Step => ({
  action: 'Commit (✓ or Enter)',
  status: FormStatus.Dirty,
  values: { field: shown(value), pending: shown(value), saved: OLD },
  from: Lane.Draft,
  to: Lane.Pending,
  ui: { text: value, press: Press.Commit },
  caption: writes(value),
})

const edit = (mode: Mode, value: string): Step[] =>
  mode.isInline ? [draft(value), commit(value)] : [type(value)]

const submitting: Step = {
  action: 'Submit',
  status: FormStatus.Submitting,
  values: { field: NEW, pending: NEW, saved: OLD },
  from: Lane.Pending,
  to: Lane.Saved,
  ui: { text: NEW, press: Press.Submit, busy: true },
  caption: {
    default: `Valid, so the form calls model.save() (or @onSubmit). Submit is busy, and a second submit joins this one.`,
    'warp-drive': `Valid, so the form calls record.save(). Submit is busy, and a second submit joins this one.`,
    changeset: `Valid, so the form calls changeset.save(): it applies ${NEW} to the model, then calls model.save().`,
  },
}

const saved: Step = {
  action: 'Saved',
  status: FormStatus.Clean,
  values: { field: NEW, saved: NEW },
  from: Lane.Pending,
  to: Lane.Saved,
  ui: { text: NEW },
  caption: {
    default: `Saved. The form records ${NEW} as the new baseline, so it is clean again.`,
    'warp-drive': `Saved. The server has ${NEW}, the record is clean, and so is the form.`,
    changeset: `Saved. The model says ${NEW}, the changeset is empty again, and the form is clean.`,
  },
}

const failed: Step = {
  action: 'The save fails',
  status: FormStatus.Dirty,
  values: { field: NEW, pending: NEW, saved: OLD },
  from: Lane.Saved,
  to: Lane.Pending,
  ui: { text: NEW, error: { 'warp-drive': 'Name is taken' } },
  caption: {
    default: `The save rejects. The model still holds ${NEW} and the baseline is still ${OLD}, so the form stays dirty: retry, or Reset.`,
    'warp-drive': `The save rejects with a 422. record.errors shows on the field, and the record keeps ${NEW} until you retry or Reset.`,
    changeset: `The save rejects. The adapter puts ${OLD} back on the model, and ${NEW} stays in the changeset to retry or Reset.`,
  },
}

const invalid: Step = {
  action: 'Submit',
  status: FormStatus.Invalid,
  values: { field: BLANK, pending: BLANK, saved: OLD },
  ui: { text: '', press: Press.Submit, error: same(REQUIRED) },
  caption: {
    default: `Submit runs the @validator first. It fails, so nothing saves: the error shows on its field, which gets focus.`,
    'warp-drive': `Submit runs the @validator before record.save(). It fails, so nothing reaches the server.`,
    changeset: `Submit runs changesetValidator, and changeset.validate() fails, so changeset.save() never runs.`,
  },
}

/** Fixing the value after a failed submit: the form re-validates on every change. */
const fix = (mode: Mode): Step[] => {
  const steps = edit(mode, NEW)
  const last = steps[steps.length - 1]!
  steps[steps.length - 1] = {
    ...last,
    caption: same(
      `After a failed submit the form re-validates on every change. ${NEW} is valid, so the error clears and the form is dirty again.`,
    ),
  }
  return steps
}

const reset: Step = {
  action: 'Reset',
  status: FormStatus.Clean,
  values: { field: OLD, saved: OLD },
  from: Lane.Pending,
  to: Lane.Field,
  ui: { text: OLD, press: Press.Reset },
  caption: {
    default: `Native rollback: the form writes each field's baseline, ${OLD}, back to the model with set(). No data layer needed.`,
    'warp-drive': `Reset calls record.rollbackAttributes(): every attribute goes back to its last saved value.`,
    changeset: `Reset calls changeset.rollback(): the pending change is dropped. The model never saw it.`,
  },
}

const cancel: Step = {
  action: 'Cancel (✕ or Esc)',
  status: FormStatus.Clean,
  values: { field: OLD, saved: OLD },
  from: Lane.Draft,
  to: Lane.Field,
  ui: { text: OLD, press: Press.Cancel },
  caption: same(`Cancel drops the draft before anything is written. The form never left clean.`),
}

function stepsFor(mode: Mode, scenario: Scenario): Step[] {
  return Scenario.match(scenario)
    .when([Scenario.Commit], () => [start, ...edit(mode, NEW), submitting, saved])
    .when([Scenario.Rollback], () =>
      mode.isInline
        ? [start, draft(NEW), cancel, ...edit(mode, NEW), reset]
        : [start, type(NEW), reset],
    )
    .when([Scenario.Invalid], () => [
      start,
      ...edit(mode, ''),
      invalid,
      ...fix(mode),
      submitting,
      saved,
    ])
    .when([Scenario.Failed], () => [start, ...edit(mode, NEW), submitting, failed])
    .exhaustive()
}

const LANES: Record<LayerKey, { pending: string; saved: string }> = {
  default: { pending: 'Model', saved: 'Baseline (last save)' },
  'warp-drive': { pending: 'Record (unsaved)', saved: 'Server' },
  changeset: { pending: 'Changeset', saved: 'Model' },
}

const PLAY_EVERY_MS = 2200

/** The arrow from a lane to the next one, for the move of a step. The last lane has none. */
function arrowOf(step: Step, lane: Lane, next: Lane | undefined): string | null {
  if (next === undefined) return null
  if (step.from === lane && step.to === next) return 'forward'
  return step.to === lane && step.from === next ? 'back' : 'idle'
}

/** Commit and cancel close the inline editor; a badge shows which one was pressed. */
function markOf(press: Press | undefined): string | null {
  if (press?.isCommit) return '✓'
  return press?.isCancel ? '✕' : null
}

/**
 * An animated walk through the form's state machine: what each step does to the value and to
 * `f.state.status`, in a form or inline, with the default adapter, a WarpDrive record, or an
 * ember-changeset changeset.
 */
export class CommitFlow extends Component {
  @tracked mode: Mode = Mode.Form
  @tracked layer: Layer = Layer.Default
  @tracked scenario: Scenario = Scenario.Commit
  @tracked index = 0
  timer?: ReturnType<typeof setTimeout>

  get steps(): Step[] {
    return stepsFor(this.mode, this.scenario)
  }

  get step(): Step {
    return this.steps[this.index]!
  }

  get key(): string {
    return `${this.mode}-${this.layer}-${this.scenario}-${this.index}`
  }

  get states() {
    // A real enum: its members, in order, each with a label ("Clean").
    return FormStatus.values.map(status => ({
      status,
      label: status.label,
      current: status === this.step.status,
    }))
  }

  /** The `f.state` flags behind the status. */
  get flags(): string {
    const { status } = this.step
    return `isDirty: ${status.isNotClean} · isValid: ${status.isNotInvalid} · isSubmitting: ${status.isSubmitting}`
  }

  get lanes(): FlowLane[] {
    const step = this.step
    const lanes: Lane[] = this.mode.isInline
      ? [Lane.Field, Lane.Draft, Lane.Pending, Lane.Saved]
      : [Lane.Field, Lane.Pending, Lane.Saved]
    const labels: Record<LaneKey, string> = {
      field: 'Field',
      draft: 'Inline draft',
      ...LANES[this.layer.key],
    }
    return lanes.map((lane, i) => ({
      name: lane.value,
      label: labels[lane.key],
      value: this.valueIn(lane),
      active: step.from === lane || step.to === lane,
      arrow: arrowOf(step, lane, lanes[i + 1]),
    }))
  }

  /** The value of a lane. By default the "pending" lane is the model, so it always has one. */
  valueIn(lane: Lane): string | undefined {
    const { values } = this.step
    const value = values[lane.key]
    return this.layer.isDefault && lane.isPending ? (value ?? values.saved) : value
  }

  get ui(): FlowUi {
    const { text, editing, typing, press, busy, error } = this.step.ui
    const inline = this.mode.isInline
    return {
      text,
      typing,
      busy,
      inline,
      error: error?.[this.layer.key],
      // A form's field is always an input; an inline field only while it's open, or invalid.
      editing: !inline || Boolean(editing) || this.step.status.isInvalid,
      submit: press?.isSubmit ?? false,
      reset: press?.isReset ?? false,
      pressed: markOf(press),
    }
  }

  get caption(): string {
    return this.step.caption[this.layer.key]
  }

  get position(): string {
    return `Step ${this.index + 1} of ${this.steps.length}: ${this.step.action}`
  }

  get isFirst(): boolean {
    return this.index === 0
  }

  get isLast(): boolean {
    return this.index === this.steps.length - 1
  }

  // A single toggle group gives '' when the pressed item is pressed again: keep the setting.
  setMode = (value: string) => {
    const mode = Mode.valueFor(value)
    if (mode) this.mode = mode
    this.restart()
  }

  setLayer = (value: string) => {
    const layer = Layer.valueFor(value)
    if (layer) this.layer = layer
    this.restart()
  }

  setScenario = (value: string) => {
    const scenario = Scenario.valueFor(value)
    if (scenario) this.scenario = scenario
    this.restart()
  }

  restart() {
    this.stop()
    this.index = 0
  }

  next = () => {
    this.stop()
    if (!this.isLast) this.index++
  }

  back = () => {
    this.stop()
    if (!this.isFirst) this.index--
  }

  play = () => {
    this.stop()
    this.index = 0
    const tick = () => {
      if (this.isLast) return this.stop()
      this.index++
      this.timer = setTimeout(tick, PLAY_EVERY_MS)
    }
    this.timer = setTimeout(tick, PLAY_EVERY_MS / 2)
  }

  stop() {
    clearTimeout(this.timer)
    this.timer = undefined
  }

  willDestroy() {
    super.willDestroy()
    this.stop()
  }

  <template>
    <figure class="flow">
      <div class="flow-controls">
        <ToggleGroup
          @type="single"
          @variant="outline"
          @size="sm"
          @spacing={{0}}
          @value={{this.layer.value}}
          @onValueChange={{this.setLayer}}
          class="flow-toggle"
          aria-label="Data layer"
          as |g|
        >
          {{#each LAYERS as |layer|}}
            <g.Item @value={{layer.value}} data-test-flow-layer={{layer.value}}>
              {{layer.title}}
            </g.Item>
          {{/each}}
        </ToggleGroup>
        <ToggleGroup
          @type="single"
          @variant="outline"
          @size="sm"
          @spacing={{0}}
          @value={{this.mode.value}}
          @onValueChange={{this.setMode}}
          class="flow-toggle"
          aria-label="Mode"
          as |g|
        >
          {{#each MODES as |mode|}}
            <g.Item @value={{mode.value}} data-test-flow-mode={{mode.value}}>
              {{mode.label}}
            </g.Item>
          {{/each}}
        </ToggleGroup>
        <ToggleGroup
          @type="single"
          @variant="outline"
          @size="sm"
          @spacing={{0}}
          @value={{this.scenario.value}}
          @onValueChange={{this.setScenario}}
          class="flow-toggle"
          aria-label="Scenario"
          as |g|
        >
          {{#each SCENARIOS as |scenario|}}
            <g.Item @value={{scenario.value}} data-test-flow-scenario={{scenario.value}}>
              {{scenario.title}}
            </g.Item>
          {{/each}}
        </ToggleGroup>
      </div>

      <FlowDrawing @ui={{this.ui}} @stepKey={{this.key}} />

      <FlowMachine
        @states={{this.states}}
        @status={{this.step.status.value}}
        @flags={{this.flags}}
      />

      <FlowLanes @lanes={{this.lanes}} @stepKey={{this.key}} />

      <figcaption class="flow-caption" aria-live="polite" data-test-flow-caption>
        <strong>{{this.position}}.</strong>
        {{this.caption}}
      </figcaption>

      <div class="flow-steps">
        <Button @size="sm" data-test-flow-play {{on "click" this.play}}>Play</Button>
        <Button
          @variant="outline"
          @size="sm"
          disabled={{this.isFirst}}
          data-test-flow-back
          {{on "click" this.back}}
        >Back</Button>
        <Button
          @variant="outline"
          @size="sm"
          disabled={{this.isLast}}
          data-test-flow-next
          {{on "click" this.next}}
        >Next</Button>
      </div>
    </figure>
  </template>
}
