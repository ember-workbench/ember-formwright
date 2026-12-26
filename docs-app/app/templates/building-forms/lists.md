# Lists

Use `f.List` to edit an array of objects: the line items of an order, the contacts of a
company. Each item is a [nested form](./nested-forms.md) for one element of the array.

<Example @name="lists" @title="An order and its line items" />

## The parts

`f.List @for="lines"` yields these parts:

- **`l.Item`**: renders once for each element. It yields an item form with `Field`, `Form`,
  `List`, `Errors` and `state`, and the `index` of the item.
- **`item.Remove`**, **`item.MoveUp`** and **`item.MoveDown`**: buttons that change the array.
  Each button has an accessible name, for example "Remove item 2".
- **`l.Add`**: a button that adds the value that `@add` returns. With no block, its text is
  "Add".
- **`l.Empty`**: shows its block when the array is empty.
- **`l.Errors`**: the errors of the array itself, for example from `minItems`.

With `@legend`, the list renders as a `<fieldset>` with that legend.

## How it behaves

- **A new array for each change.** Add, remove and move set a new array on the model, so
  tracking sees the change. The form is dirty after each change.
- **Reset puts back the array.** Reset brings back the first array, in its first order, and the
  first values of each item.
- **Errors by path.** A validator returns errors such as `lines.0.sku`. The error shows on the
  `sku` field of the first item.
- **Disabled and readonly.** In a disabled or readonly form, the add, remove and move buttons
  are disabled.
- **Focus.** After an add, focus goes to the first control of the new item. After a remove, focus
  goes to the add button.

## Test a list

Declare the list in a harness with `@list(ItemHarness)`. Then use `length`, `item(i)`, `add()`,
`remove(i)` and `move(from, to)`:

```ts
class OrderHarness extends FormHarness {
  @list(LineHarness) declare lines: ListHarness<LineHarness>
}

await ui.lines.add()
await ui.lines.item(1).sku.fillIn('WALNUT')
```
