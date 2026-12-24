# Rich text

`@ember-formwright/tiptap` adds a rich-text editor. It uses [Tiptap](https://tiptap.dev) 3 and
its StarterKit: headings, bold, italic, strikethrough, lists, quotes, undo and redo. It has a
toolbar and Tiptap's markdown shortcuts.

```bash
npm install @ember-formwright/tiptap @tiptap/core @tiptap/pm @tiptap/starter-kit
```

Or copy the source into your app, so that you can change it
([Copy the source](../getting-started/copy.md)):

```bash
npx ember-formwright add tiptap
```

```ts
// app/app.ts
import { registerTiptapControl } from '@ember-formwright/tiptap'
import '@ember-formwright/tiptap/theme.css' // optional: follows the Formwright theme

registerTiptapControl() // @control="rich-text"
```

The package types these names for Glint: which paths each fits, and which args it takes. If
you register under other names, [declare them](./custom-controls.md#use-it-pass-it-or-register-it).

## Writing and formatting

The field stores HTML. Select some text. Then press a toolbar button. You can also type a
shortcut, for example `Ctrl`/`⌘`+`B` for bold. Type `## ` at the start of a line for a heading,
or `- ` for a list. Each button shows whether its formatting is active at the cursor
(`aria-pressed`).

<Example @name="controls-rich-text" @title="A rich-text body, stored as HTML" />

An empty editor stores `''`, so a required check works as it does for a textarea. A value from
outside (a reset, a rollback, a record reload) replaces the document. It does not count as a
change.

## Choosing the toolbar, storing JSON

Arguments for the editor go on `field.Control`:

| Argument                       |                                                                                                                                                           |
| ------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `@output`                      | `"html"` (default) stores an HTML string; `"json"` stores Tiptap's JSON document, and `null` when empty.                                                  |
| `@toolbar`                     | The buttons to show: `bold`, `italic`, `strike`, `heading-2`, `heading-3`, `bullet-list`, `ordered-list`, `blockquote`, `undo`, `redo`. `false` hides it. |
| `@extensions`                  | More Tiptap extensions, added after StarterKit.                                                                                                           |
| `@starterKit`                  | StarterKit's options, for example `{ heading: { levels: [2, 3] } }`.                                                                                      |
| `@toolLabels`, `@toolbarLabel` | Button names, by tool (`{ bold: 'Strong' }`), and the toolbar's. Default: the translator's. See [Translation](../internationalization/translation.md).    |

The control reads `@extensions` and `@starterKit` once, when it creates the editor.

<Example @name="controls-rich-text-json" @title="A comment box: three buttons, stored as JSON" />

## Inline forms

An inline form shows a field's value as text, and HTML is not text. Give the field
`toPlainText` as its `@format`. It reads both HTML and JSON:

```gts
import { toPlainText } from '@ember-formwright/tiptap'

<Form @model={{@post}} @inline={{true}} as |f|>
  <f.Field @for="body" @control="rich-text" @label="Body" @format={{toPlainText}} />
</Form>
```

In confirm and inline modes, Enter starts a new paragraph and does not commit the edit. Commit
with ✓. Escape cancels as usual.

## Testing

`RichTextHarness`, from `@ember-formwright/tiptap/test-support`, extends
[`FieldHarness`](../going-further/testing.md#field-harnesses). It adds `html`, `text`,
`setContent(html)`, `typeText(text)`, `selectAll()`, `press(button)`, `isActive(button)`,
`tools`, `isEditable` and `editor` (the Tiptap editor). The harness enters text through Tiptap's
commands, because ProseMirror does not react to synthetic key events. It applies formatting
through the toolbar, as a user does. Each example's **Test** tab uses it.

<div class="callout">

**Known limits**

- The editor is a `div` with `role="textbox"`, which `<label for>` does not name. The control
  passes the field's `@label` as `aria-label`. A click on the label focuses the editor.
- The editor does not submit with a native `<form>`, because there is no `<input name>`. The
  control sets `data-fw-name` to the field's path.
- The stored HTML is whatever Tiptap's schema allows, but it is still user input. Sanitize it
  on the server before you render it anywhere else.

</div>
