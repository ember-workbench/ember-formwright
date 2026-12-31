import Component from '@glimmer/component'
import { on } from '@ember/modifier'
import { isString } from '@sindresorhus/is'
import type { ControlSignature, LengthArgs, RangeArgs } from './signature.ts'
import { fromLocalInput, fromTimeInput, offsetOf, toLocalInput, toTimeInput } from './zoned.ts'

const NATIVE_TYPES: Record<string, string> = { input: 'text', datetime: 'datetime-local' }
const NUMERIC = new Set(['number', 'range'])

export default class Input extends Component<
  ControlSignature<string | number | null, LengthArgs & RangeArgs>
> {
  get inputType() {
    return NATIVE_TYPES[this.args.type] ?? this.args.type
  }

  /** The offset of the time that the user cleared: the next time gets the same one. */
  private offset: string | undefined

  get displayValue() {
    return this.native(this.args.value) ?? ''
  }

  get min() {
    return this.native(this.args.min)
  }

  get max() {
    return this.native(this.args.max)
  }

  /** A stored value, or a limit, as the text that the native input reads. */
  native<T>(value: T): T | string {
    if (!isString(value)) return value
    if (this.args.type === 'datetime') return toLocalInput(value)
    return this.args.type === 'time' ? toTimeInput(value) : value
  }

  /** The text of the native input as the value to store. */
  stored(raw: string): string | number | null {
    if (NUMERIC.has(this.args.type)) return raw === '' ? null : Number(raw)
    if (this.args.type === 'datetime') return fromLocalInput(raw)
    if (this.args.type !== 'time') return raw
    this.offset = offsetOf(String(this.args.value ?? '')) ?? this.offset
    return fromTimeInput(raw, this.offset)
  }

  onInput = (event: Event) => {
    this.args.onChange(this.stored((event.target as HTMLInputElement).value))
  }

  <template>
    <input
      id={{@id}}
      name={{@name}}
      class="fw-control fw-input"
      type={{this.inputType}}
      value={{this.displayValue}}
      placeholder={{@placeholder}}
      disabled={{@disabled}}
      readonly={{@readonly}}
      required={{@required}}
      aria-invalid={{if @invalid "true"}}
      aria-describedby={{@describedBy}}
      maxlength={{@maxLength}}
      min={{this.min}}
      max={{this.max}}
      step={{@step}}
      data-test-fw-control={{@type}}
      ...attributes
      {{on "input" this.onInput}}
    />
  </template>
}
