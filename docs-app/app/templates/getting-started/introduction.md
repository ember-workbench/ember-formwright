# Introduction

Formwright is a form library for Ember. You describe a form as one `<Form>` and one
`<f.Field>` per value. Formwright does everything else. It ties labels to their inputs and sets
`aria-invalid` at the right moment. Screen readers announce its hints and error messages. It
also handles dirty state and reset, and saves nested records in the right order.

<Example @name="getting-started" @title="A first form" />

Every example in this guide is live. Type into it. Then watch **The model, live** change. The
**Template** tab shows the example's exact source. **Test** shows the test that covers it.

## Install

```bash
npm install @ember-formwright/ember
npm install --save-dev @ember-formwright/test-support
```

Or copy the source of the components into your app, so that you can change them
([Copy the source](copy.md)):

```bash
npx ember-formwright add form
```

Formwright works with Ember 6.12 LTS and 7, in Vite (Embroider) apps and classic ember-cli
apps. It is a v2 addon. Import what you use into `.gjs`/`.gts` files.

```ts
import { Form } from '@ember-formwright/ember'

// Optional: a theme driven by --fw-* custom properties. See "Theming".
import '@ember-formwright/ember/theme.css'
```

## How it works

To use Formwright, follow three steps. They are the same three steps as in ember-foxy-forms:

1. **Give the form a model.** It can be a plain object or a class with `@tracked` fields. It can
   also be a WarpDrive / ember-data record, or an ember-changeset changeset.
2. **Tell each field which value it edits**, with `@for="email"` or a nested path such as
   `@for="address.city"`.
3. **Pick a control** with `@control`, for example `email`, `select` or `checkbox`, or your own
   component.

The form reads values from the model, writes changes back, validates, and saves.

Each save sends an `Idempotency-Key` header. Add a middleware to your server, and a retry after a
lost response saves one time. See [Idempotent submits](../going-further/idempotency.md).

<div class="callout callout--tip">

**Coming from ember-foxy-forms?**

Formwright is its successor. The ideas stay the same. But Formwright uses named arguments only
(`@for="name"`, not positional params). It uses `.gts` imports instead of globally resolved
components, and any Standard Schema validator. The
[migration guide](https://github.com/ember-workbench/ember-formwright/blob/main/MIGRATION.md) maps every
old component and argument to its replacement.

</div>
