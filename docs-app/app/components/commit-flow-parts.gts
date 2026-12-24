import type { TOC } from '@ember/component/template-only'
import type { FormStatus } from '@ember-formwright/ember'

/*
 * The parts of the diagram in commit-flow.gts. Each part has `~` around its content, so it adds
 * no white space to the page.
 */

/** One item keyed by step, so its element is re-created (and re-animated) on every step. */
const keyed = (key: string) => [key]

/** What the drawn controls show in one step. */
export interface FlowUi {
  text: string
  typing: boolean | undefined
  busy: boolean | undefined
  inline: boolean
  error: string | undefined
  editing: boolean
  submit: boolean
  reset: boolean
  /** The mark of the button that closed the inline editor. */
  pressed: string | null
}

export interface FlowLane {
  name: string
  label: string
  value: string | undefined
  active: boolean
  arrow: string | null
}

export interface FlowState {
  status: FormStatus
  label: string
  current: boolean
}

const FlowActions: TOC<{ Args: { ui: FlowUi } }> = <template>
  {{~#let @ui as |ui|~}}
    <span class="flow-ui-actions">
      <span
        class="flow-ui-button is-primary {{if ui.submit 'is-pressed'}}"
        data-test-flow-ui-submit
      >{{if ui.busy "Saving…" "Submit"}}</span>
      <span class="flow-ui-button {{if ui.reset 'is-pressed'}}" data-test-flow-ui-reset>Reset</span>
    </span>
  {{~/let~}}
</template>

/** A drawing of the form's controls; the caption says the same thing in words. */
export const FlowDrawing: TOC<{ Args: { ui: FlowUi; stepKey: string } }> = <template>
  {{~#let @ui as |ui|~}}
    <div class="flow-ui" aria-hidden="true">
      <span class="flow-ui-label">Name</span>
      {{#each (keyed @stepKey) key="@identity"}}
        {{#if ui.editing}}
          <span class="flow-ui-input {{if ui.error 'is-invalid'}}" data-test-flow-ui-input><span
              class={{if ui.typing "flow-typed"}}
            >{{ui.text}}</span></span>
          {{#if ui.inline}}
            <span class="flow-ui-button" data-test-flow-ui-commit>✓</span>
            <span class="flow-ui-button" data-test-flow-ui-cancel>✕</span>
          {{/if}}
        {{else}}
          <span class="flow-ui-display" data-test-flow-ui-display>{{ui.text}}</span>
          {{#if ui.pressed}}
            <span class="flow-ui-button is-pressed" data-test-flow-ui-pressed>{{ui.pressed}}</span>
          {{/if}}
        {{/if}}
        <FlowActions @ui={{ui}} />
        {{#if ui.error}}
          <span class="flow-ui-error" data-test-flow-ui-error>{{ui.error}}</span>
        {{/if}}
      {{/each}}
    </div>
  {{~/let~}}
</template>

/** The states of the form, with the current one, and `f.state`. */
export const FlowMachine: TOC<{
  Args: { states: FlowState[]; status: string; flags: string }
}> = <template>
  {{~#let @states as |states|~}}
    <div class="flow-machine">
      <ol class="flow-states" aria-label="The form's status">
        {{#each states as |state|}}
          <li
            class="flow-state is-{{state.status.value}}"
            aria-current={{if state.current "step"}}
            data-test-flow-state={{state.status.value}}
          >{{state.label}}</li>
        {{/each}}
      </ol>
      <code class="flow-status" data-test-flow-status>
        f.state.status: '{{@status}}' ·
        {{@flags}}
      </code>
    </div>
  {{~/let~}}
</template>

/** Where the value is. */
export const FlowLanes: TOC<{ Args: { lanes: FlowLane[]; stepKey: string } }> = <template>
  {{~#let @lanes as |lanes|~}}
    <ol class="flow-lanes" aria-label="Where the value is">
      {{#each lanes as |lane|}}
        <li class="flow-lane {{if lane.active 'is-active'}}" data-test-flow-lane={{lane.name}}>
          <span class="flow-lane-label">{{lane.label}}</span>
          {{#each (keyed @stepKey) key="@identity"}}
            {{#if lane.value}}
              <span class="flow-chip" data-test-flow-value>{{lane.value}}</span>
            {{else}}
              <span class="flow-empty">empty</span>
            {{/if}}
          {{/each}}
        </li>
        {{#if lane.arrow}}
          <li class="flow-arrow is-{{lane.arrow}}" aria-hidden="true"></li>
        {{/if}}
      {{/each}}
    </ol>
  {{~/let~}}
</template>
