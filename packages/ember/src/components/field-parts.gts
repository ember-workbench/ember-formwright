import type { TOC } from '@ember/component/template-only'
import { hash } from '@ember/helper'
import { on } from '@ember/modifier'
import type Field from './field.gts'
import Errors from './errors.gts'
import type { FieldBlockParams } from '../layout.ts'
import ButtonIcon from './button-icon.gts'

/*
 * The parts a layout arranges (see FieldLayoutParts). Each is bound to its field by the
 * field itself; a layout invokes them without args.
 */

interface PartSignature<E extends Element> {
  Element: E
  Args: { field: Field<any, any, any, any> }
}

/** `<label for>` the control, or a group's `<legend>`. */
export const FieldLabel: TOC<PartSignature<HTMLLabelElement | HTMLLegendElement>> = <template>
  {{#if @field.args.label}}
    {{#if @field.isGroup}}
      <legend class="fw-label" data-test-fw-label ...attributes>
        {{@field.args.label}}{{#if @field.args.required}}<span
            class="fw-required"
            aria-hidden="true"
          >*</span>{{/if}}
      </legend>
    {{else}}
      <label class="fw-label" for={{@field.id}} data-test-fw-label ...attributes>
        {{@field.args.label}}{{#if @field.args.required}}<span
            class="fw-required"
            aria-hidden="true"
          >*</span>{{/if}}
      </label>
    {{/if}}
  {{/if}}
</template>

export const FieldHint: TOC<PartSignature<HTMLParagraphElement>> = <template>
  {{#if @field.args.hint}}
    <p id={{@field.hintId}} class="fw-hint" data-test-fw-hint ...attributes>{{@field.args.hint}}</p>
  {{/if}}
</template>

export const FieldErrors: TOC<PartSignature<HTMLDivElement>> = <template>
  <Errors @id={{@field.errorsId}} @errors={{@field.errors}} ...attributes />
</template>

/** A group control's fieldset; its content as it is for any other control. */
export const FieldGroup: TOC<PartSignature<HTMLFieldSetElement> & { Blocks: { default: [] } }> =
  <template>
    {{#if @field.isGroup}}
      <fieldset class="fw-group" aria-describedby={{@field.describedBy}} ...attributes>
        {{yield}}
      </fieldset>
    {{else}}
      {{yield}}
    {{/if}}
  </template>

interface FieldControlSignature {
  Args: { field: Field<any, any, any, any>; hasBlock: boolean }
  Blocks: { default: [FieldBlockParams] }
}

/** The inline value, the control (optionally in a popover), and the confirm buttons. */
export const FieldControl: TOC<FieldControlSignature> = <template>
  {{#let @field as |field|}}
    {{#if field.showDisplay}}
      <button
        type="button"
        class="fw-display"
        style={{field.anchorStyle}}
        disabled={{field.disabled}}
        aria-expanded={{field.expanded}}
        data-fw-anchor={{field.id}}
        data-test-fw-display
        {{on "click" field.edit}}
      >
        {{#if field.displayValue}}
          {{field.displayValue}}
        {{else}}
          <span class="fw-placeholder">{{field.args.placeholder}}</span>
        {{/if}}
      </button>
    {{/if}}

    {{#if field.showControl}}
      <div
        class="fw-control-area{{field.calloutClass}}"
        popover={{field.popoverMode}}
        style={{field.controlStyle}}
        {{field.openPopover field.useCallout}}
        {{field.focusControl field.isEditing}}
        {{on "toggle" field.onCalloutToggle}}
      >
        {{#let
          (component
            field.control
            id=field.id
            name=field.fullPath
            type=field.controlName
            value=field.controlValue
            onChange=field.onChange
            disabled=field.disabled
            readonly=field.readonly
            required=field.args.required
            invalid=field.isInvalid
            describedBy=field.controlDescribedBy
            placeholder=field.args.placeholder
            label=field.args.label
            options=field.loose.options
            optionKey=field.loose.optionKey
            optionLabel=field.loose.optionLabel
            storeKey=field.loose.storeKey
            min=field.loose.min
            max=field.loose.max
            step=field.loose.step
            maxLength=field.loose.maxLength
            showCount=field.loose.showCount
            currency=field.loose.currency
            locale=field.loose.locale
            callout=field.useCallout
          )
          as |Control|
        }}
          {{#if @hasBlock}}
            {{#if (has-block)}}
              {{yield
                (hash
                  Control=Control
                  id=field.id
                  value=field.controlValue
                  errors=field.errors
                  isInvalid=field.isInvalid
                )
              }}
            {{else}}
              {{! The layout didn't pass the field's block on: show the plain control. }}
              <Control />
            {{/if}}
          {{else}}
            <Control />
          {{/if}}
        {{/let}}

        {{#if field.showConfirm}}
          <span class="fw-confirm">
            <button
              type="button"
              class="fw-commit"
              aria-label={{field.applyLabel}}
              data-test-fw-commit
              {{on "click" field.commit}}
            ><ButtonIcon @role="commit" /></button>
            <button
              type="button"
              class="fw-cancel"
              aria-label={{field.cancelLabel}}
              data-test-fw-cancel
              {{on "click" field.cancel}}
            ><ButtonIcon @role="cancel" /></button>
          </span>
        {{/if}}
      </div>
    {{/if}}
  {{/let}}
</template>
