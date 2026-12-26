import Component from '@glimmer/component'
import { cached } from '@glimmer/tracking'
import type Owner from '@ember/owner'
import {
  Form,
  runValidator,
  type ErrorMap,
  type Validator,
  type ValidatorFn,
} from '@ember-formwright/ember'
import type { SaveContext } from '@ember-formwright/ember'
import SchemaFields, { type SchemaFieldsSignature } from './schema-fields.gts'
import { fieldsOf, type FieldHints } from './fields.ts'
import { defaultsOf, fillContainers } from './model.ts'
import { jsonSchema } from './validator.ts'

/** The value that a schema form edits. */
export type SchemaModel = Record<string, unknown>

/** The signature of `<SchemaForm>`. */
export interface SchemaFormSignature {
  Element: HTMLFormElement | HTMLFieldSetElement
  Args: {
    /** The JSON Schema, 2020-12 or draft-07. */
    schema: object
    /** The value to edit. Default: a new object from the `default` of each field. */
    model?: object
    /** Hints by path. They win over `x-formwright` in the schema. */
    hints?: FieldHints
    /** A validator that runs with the schema. The errors of the two merge by path. */
    validator?: Validator<SchemaModel>
    /** The `@name` of the form. Default "form". */
    name?: string
    /** The text of the submit button. Default: Formwright's "Submit". */
    submitText?: string
    /** No submit button: the block gives its own. */
    noSubmit?: boolean
    /** Saves the model. Default: the model's `save()`, if it has one. */
    onSubmit?: (model: SchemaModel, context: SaveContext) => unknown
    /** Called after a save. */
    didSubmit?: (model: SchemaModel) => void
    /** Called when the save throws. */
    failedSubmit?: (error: unknown) => void
    /** Called when the validation stops a submit. */
    didNotSubmit?: (errors: ErrorMap<SchemaModel>) => void
    disabled?: boolean
    readonly?: boolean
  }
  Blocks: {
    default: [SchemaFieldsSignature['Blocks']['default'][0], unknown]
  }
}

/**
 * A complete form from a JSON Schema: a Formwright form, a field for each property, and a submit
 * button. The schema is the validator. A block field (`<s.Field @for>`) replaces one field.
 */
export default class SchemaForm extends Component<SchemaFormSignature> {
  readonly model: SchemaModel

  constructor(owner: Owner, args: SchemaFormSignature['Args']) {
    super(owner, args)
    this.model =
      (args.model as SchemaModel | undefined) ??
      defaultsOf(fieldsOf(args.schema, { hints: args.hints ?? {} }))
    // Before the form renders: a nested form or a list needs a value to edit.
    fillContainers(this.model, fieldsOf(args.schema, { hints: args.hints ?? {} }))
  }

  /** The validator of the current `@schema`, with `@validator` if there is one. */
  @cached
  get validator(): Validator<SchemaModel> {
    const schema = jsonSchema<SchemaModel>(this.args.schema, { context: this })
    return this.args.validator ? both(schema, this.args.validator) : schema
  }

  <template>
    <Form
      @model={{this.model}}
      @name={{@name}}
      @validator={{this.validator}}
      @onSubmit={{@onSubmit}}
      @didSubmit={{@didSubmit}}
      @failedSubmit={{@failedSubmit}}
      @didNotSubmit={{@didNotSubmit}}
      @disabled={{@disabled}}
      @readonly={{@readonly}}
      ...attributes
      as |f|
    >
      <SchemaFields @form={{f}} @schema={{@schema}} @hints={{@hints}} as |s|>
        {{yield s f}}
      </SchemaFields>
      {{#unless @noSubmit}}
        {{#if @submitText}}
          <f.Submit>{{@submitText}}</f.Submit>
        {{else}}
          <f.Submit />
        {{/if}}
      {{/unless}}
    </Form>
  </template>
}

/** A validator that runs two validators and merges their errors by path. */
function both(a: Validator<SchemaModel>, b: Validator<SchemaModel>): ValidatorFn<SchemaModel> {
  return async model => {
    const [first, second] = await Promise.all([runValidator(a, model), runValidator(b, model)])
    const merged: Record<string, string[]> = {}
    for (const errors of [first, second] as Record<string, string[] | undefined>[]) {
      for (const [path, messages] of Object.entries(errors)) {
        if (messages?.length) (merged[path] ??= []).push(...messages)
      }
    }
    return merged as ErrorMap<SchemaModel>
  }
}
