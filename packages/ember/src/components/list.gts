import Component from '@glimmer/component'
import type Owner from '@ember/owner'
import { hash } from '@ember/helper'
import { waitForPromise } from '@ember/test-waiters'
import { modifier } from 'ember-modifier'
import type { TOC } from '@ember/component/template-only'
import type { ButtonRole } from '../icons.ts'
import type { ComponentLike, WithBoundArgs } from '@glint/template'
import type { BoundField, FormState, NestedForm, default as FormType } from './form.gts'
import Form from './form.gts'
import Button from './button.gts'
import Errors from './errors.gts'
import { translate } from '../i18n.ts'
import { messages } from '../messages.ts'
import type { Path, PathValue } from '../path.ts'

/** The element type of an array path, or `object` for a loosely typed one. */
type ItemOf<V> = V extends readonly (infer I)[] ? (I extends object ? I : object) : object

type ItemButtonRole = 'remove' | 'up' | 'down'

interface ItemButtonSignature {
  Element: HTMLButtonElement
  Args: {
    role: ItemButtonRole
    label: string
    text: string
    onClick: () => void
    disabled?: boolean
  }
  Blocks: { default: [] }
}

const when = (role: ItemButtonRole, wanted: ItemButtonRole) => (role === wanted ? '' : undefined)

/** The role of an item button, for its icon (`registerButtonIcons`). */
const iconRole = (role: ItemButtonRole): ButtonRole => `list-${role}`

/** A button of one item: its accessible name has the item number. A block replaces the text. */
const ItemButton: TOC<ItemButtonSignature> = <template>
  <Button
    @onClick={{@onClick}}
    @disabled={{@disabled}}
    @role={{iconRole @role}}
    class="fw-list-button fw-list-button--{{@role}}"
    aria-label={{@label}}
    data-test-fw-list-remove={{when @role "remove"}}
    data-test-fw-list-up={{when @role "up"}}
    data-test-fw-list-down={{when @role "down"}}
    ...attributes
  >{{#if (has-block)}}{{yield}}{{else}}{{@text}}{{/if}}</Button>
</template>

interface AddSignature {
  Element: HTMLButtonElement
  Args: { onClick: () => void; text: string; disabled?: boolean }
  Blocks: { default: [] }
}

/** Adds an item with the list's `@add`. */
const Add: TOC<AddSignature> = <template>
  <Button
    @onClick={{@onClick}}
    @disabled={{@disabled}}
    @role="list-add"
    class="fw-list-add"
    data-test-fw-list-add
    ...attributes
  >{{#if (has-block)}}{{yield}}{{else}}{{@text}}{{/if}}</Button>
</template>

interface EmptySignature {
  Args: { isEmpty: boolean }
  Blocks: { default: [] }
}

/** Renders its block only when the list has no items. */
const Empty: TOC<EmptySignature> = <template>{{#if @isEmpty}}{{yield}}{{/if}}</template>

/** What `<l.Item as |item|>` yields for each element of the list. */
export interface ListItem<I extends object> {
  Field: BoundField<I>
  Form: NestedForm
  /** A list inside the item. */
  List: BoundList<I>
  Errors: WithBoundArgs<typeof Errors, 'errors'>
  state: FormState<I>
  /** The position of the item, from 0. */
  index: number
  /** Removes this item. */
  Remove: WithBoundArgs<typeof ItemButton, 'role' | 'label' | 'text' | 'onClick' | 'disabled'>
  /** Moves this item one place up. Disabled on the first item. */
  MoveUp: WithBoundArgs<typeof ItemButton, 'role' | 'label' | 'text' | 'onClick' | 'disabled'>
  /** Moves this item one place down. Disabled on the last item. */
  MoveDown: WithBoundArgs<typeof ItemButton, 'role' | 'label' | 'text' | 'onClick' | 'disabled'>
}

interface ItemsSignature {
  Args: { list: List<any, any> }
  Blocks: { default: [ListItem<any>] }
}

/** One nested form for each element, keyed by the element, so an item keeps its state when it moves. */
const Items: TOC<ItemsSignature> = <template>
  {{#each @list.items key="@identity" as |model index|}}
    <Form
      @parent={{@list.args.form}}
      @model={{model}}
      @name={{@list.itemName index}}
      @scope={{@list.itemName index}}
      class="fw-list-item"
      as |item|
    >
      {{yield
        (hash
          Field=item.Field
          Form=item.Form
          List=item.List
          Errors=item.Errors
          state=item.state
          index=index
          Remove=(component
            ItemButton
            role="remove"
            label=(@list.removeLabel index)
            text=@list.removeText
            onClick=(@list.removeAt index)
            disabled=@list.locked
          )
          MoveUp=(component
            ItemButton
            role="up"
            label=(@list.upLabel index)
            text="↑"
            onClick=(@list.upAt index)
            disabled=(@list.cannotMoveUp index)
          )
          MoveDown=(component
            ItemButton
            role="down"
            label=(@list.downLabel index)
            text="↓"
            onClick=(@list.downAt index)
            disabled=(@list.cannotMoveDown index)
          )
        )
      }}
    </Form>
  {{/each}}
</template>

export interface ListSignature<M extends object, P extends Path<M>> {
  Element: HTMLFieldSetElement | HTMLDivElement
  Args: {
    /** Set by `f.List`; don't pass it yourself. */
    form: FormType<M>
    /** The path of the array in the form's model. */
    for: P
    /** Makes a new item for `l.Add`. */
    add?: () => ItemOf<PathValue<M, P>>
    /** A legend: the list renders as a `<fieldset>` with it. */
    legend?: string
  }
  Blocks: {
    default: [
      {
        Item: ComponentLike<{ Blocks: { default: [ListItem<ItemOf<PathValue<M, P>>>] } }>
        Add: WithBoundArgs<typeof Add, 'onClick' | 'text' | 'disabled'>
        Empty: WithBoundArgs<typeof Empty, 'isEmpty'>
        Errors: WithBoundArgs<typeof Errors, 'errors'>
        items: readonly ItemOf<PathValue<M, P>>[]
      },
    ]
  }
}

/**
 * `f.List`: a list bound to its form. Generic over the path, so its items, `@add` and the
 * item fields take the element type of the array at `@for`.
 */
export type BoundList<M extends object> = abstract new <P extends Path<M>>(
  ...args: any
) => InstanceType<
  ComponentLike<{
    Element: ListSignature<M, P>['Element']
    Args: Omit<ListSignature<M, P>['Args'], 'form'>
    Blocks: ListSignature<M, P>['Blocks']
  }>
>

/**
 * Edits an array of objects. Each element renders as a nested form. The list registers its
 * array path with the form: add, remove and move make the form dirty, and reset puts back the
 * array. Each change writes a new array, so tracking sees it.
 */
export default class List<M extends object, P extends Path<M>> extends Component<
  ListSignature<M, P>
> {
  element?: HTMLElement

  constructor(owner: Owner, args: ListSignature<M, P>['Args']) {
    super(owner, args)
    args.form.register(this)
  }

  get path(): string {
    return String(this.args.for)
  }

  get items(): readonly ItemOf<PathValue<M, P>>[] {
    const value = this.args.form.readAt(this.path)
    return Array.isArray(value) ? (value as ItemOf<PathValue<M, P>>[]) : []
  }

  get isEmpty(): boolean {
    return this.items.length === 0
  }

  /** The form is disabled or readonly: its items stay as they are. */
  get locked(): boolean {
    return this.args.form.disabled || this.args.form.readonly
  }

  get errors(): string[] {
    return this.args.form.errorsFor(this.path as Path<M>)
  }

  get addText(): string {
    return translate(this, messages.listAdd)
  }

  get removeText(): string {
    return translate(this, messages.listRemoveText)
  }

  /** A list holds no value of its own that waits for a commit. */
  discard(): void {}

  write(items: readonly object[]): void {
    this.args.form.commit(this.path as P, items as PathValue<M, P>)
  }

  add = (): void => {
    const item = this.args.add?.()
    if (!item) return
    this.write([...this.items, item])
    void waitForPromise(this.focusItem(this.items.length - 1))
  }

  remove(index: number): void {
    this.write(this.items.filter((_, i) => i !== index))
    void waitForPromise(this.focusAdd())
  }

  move(index: number, by: number): void {
    const to = index + by
    if (to < 0 || to >= this.items.length) return
    const items = [...this.items]
    const [item] = items.splice(index, 1)
    items.splice(to, 0, item!)
    this.write(items)
  }

  itemName = (index: number): string => `${this.path}.${index}`
  isFirst = (index: number): boolean => index === 0
  isLast = (index: number): boolean => index === this.items.length - 1
  cannotMoveUp = (index: number): boolean => this.locked || this.isFirst(index)
  cannotMoveDown = (index: number): boolean => this.locked || this.isLast(index)
  removeAt = (index: number) => () => this.remove(index)
  upAt = (index: number) => () => this.move(index, -1)
  downAt = (index: number) => () => this.move(index, 1)
  removeLabel = (index: number) => translate(this, messages.listRemove, { number: index + 1 })
  upLabel = (index: number) => translate(this, messages.listUp, { number: index + 1 })
  downLabel = (index: number) => translate(this, messages.listDown, { number: index + 1 })

  /** Focus goes to the first control of the new item, after it renders. */
  async focusItem(index: number): Promise<void> {
    await new Promise(resolve => requestAnimationFrame(resolve))
    this.element
      ?.querySelector(`[data-test-fw-form="${this.itemName(index)}"]`)
      ?.querySelector<HTMLElement>('input, select, textarea')
      ?.focus()
  }

  /** Focus goes to the add button, so it does not drop to the page when an item goes. */
  async focusAdd(): Promise<void> {
    await new Promise(resolve => requestAnimationFrame(resolve))
    this.element?.querySelector<HTMLElement>('[data-test-fw-list-add]')?.focus()
  }

  capture = modifier((element: HTMLElement) => {
    this.element = element
  })

  willDestroy(): void {
    super.willDestroy()
    this.args.form.unregister(this)
  }

  <template>
    {{#if @legend}}
      <fieldset class="fw-list" data-test-fw-list={{this.path}} ...attributes {{this.capture}}>
        <legend class="fw-legend">{{@legend}}</legend>
        {{yield
          (hash
            Item=(component Items list=this)
            Add=(component Add onClick=this.add text=this.addText disabled=this.locked)
            Empty=(component Empty isEmpty=this.isEmpty)
            Errors=(component Errors errors=this.errors)
            items=this.items
          )
        }}
      </fieldset>
    {{else}}
      <div class="fw-list" data-test-fw-list={{this.path}} ...attributes {{this.capture}}>
        {{yield
          (hash
            Item=(component Items list=this)
            Add=(component Add onClick=this.add text=this.addText disabled=this.locked)
            Empty=(component Empty isEmpty=this.isEmpty)
            Errors=(component Errors errors=this.errors)
            items=this.items
          )
        }}
      </div>
    {{/if}}
  </template>
}
