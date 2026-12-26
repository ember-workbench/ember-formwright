# @ember-formwright/test-support

## 4.5.0

No changes in this release.

## 4.4.0

### Minor Changes

- 6fc0275: Icons for the built-in buttons. Each button has a role (`submit`, `reset`, `commit`, `cancel`,
  `list-add`, `list-remove`, `list-up`, `list-down`, `file-remove`, `file-retry`). Register one
  icon for each role with `registerButtonIcons(owner, icons)`, and every form shows it. `@icon` on
  `<f.Submit>`, `<f.Reset>` or `<f.Button>` changes one button. `ButtonIcon` draws the same icon
  in a button that you write. Without registered icons, nothing changes.

## 4.3.0

### Patch Changes

- b530af8: The harnesses read more of a form without raw DOM queries:

  - `part()` on `FormHarness` and `FieldHarness`, and `testElement()`, give a `PartHarness` for one `data-test-*` element. Each read of a `PartHarness` has a `should`.
  - `attribute()` on `FormHarness` and `FieldHarness`, `legend` and `fieldPaths` on `FormHarness`.
  - `hasControl`, `popover` and `clickControl()` on `FieldHarness`, and `selectedText` on `SelectHarness`.
  - `addButton` and `itemButton()` on `ListHarness`, and `selectedBranch()` and `selectBranch()` on `SchemaFormHarness`.

## 4.2.0

### Minor Changes

- e2b93de: Add `f.List`, which edits an array of objects. Each item is a nested form, keyed by its object, so an edit stays with its item when the item moves. Add, remove and move write a new array, make the form dirty, and reset puts the array back. A root error at `lines.1.quantity` shows on the quantity field of item 2. The item buttons have accessible names with the item number. Test support adds `ListHarness` and the `@list` decorator.
- 87f319d: Add `<SchemaForm>` and `<SchemaFields>`. `<SchemaForm @schema @model>` renders a complete form from a JSON Schema: a field for each property, with the control of its type, a nested form for each object, an `f.List` for each array of objects, and the schema as the validator. With no `@model`, it makes one from the `default` of each field. `<SchemaFields @form={{f}} @schema>` renders only the fields, inside a form that the app owns. A block field, `<s.Field @for="address">`, replaces the generated field at its path. Each `f.List` item also yields `List`. Test support adds `SchemaFormHarness`, which finds a field by its full path (`address.city`, `lines.0.sku`) and picks the harness of its control.

### Patch Changes

- 0a9039c: The homepage and the docs links are now on https://ember-workbench.dev/.

## 4.1.0

### Patch Changes

- af82ccc: Accept Switchyard 0.8 and Harnessed 0.11. An app on these versions now gets one copy of each.

  - `@ember-formwright/ember` accepts `@switchyard-ts/core` and `@switchyard-ts/ember` at `>=0.1.0 <0.9.0`. Before, it accepted only `^0.1.0`.
  - `@ember-formwright/test-support` accepts `@harnessed-ts/core` at `^0.10.0 || ^0.11.0`.

  The ranges keep the old versions, so an app on Switchyard 0.1 or Harnessed 0.10 continues to work. The gate passes with Switchyard 0.8.0 and Harnessed 0.11.0, with no change to the code. The maintainer can change the ranges to accept only the new versions.

## 4.0.1

### Patch Changes

- 4123c2f: Publish through OIDC trusted publishing only, with the Ember Workbench release kit. Each version from this release on has npm provenance.

## 4.0.0

### Major Changes

- 3f8a53f: `FormHarness` and `FieldHarness` (and every field harness) now extend `ComponentHarness` from `@harnessed-ts/core`. All names, methods and return types stay the same.

  Import `@harnessed-ts/should/register` once in `tests/test-helper.ts` to use `should` assertions:

  - `await form.email.read('value').should.equal('ada@example.com')` asserts on a getter. `read(name)` gives a `should` to each getter.
  - `await form.should.not.be.absent()` and `await form.email.should.be.absent()` assert on the form or field element.
  - Every method has a `should`: `await form.owner.options.should.eql(['Ada', 'Grace'])`.

  `read(name, ...args)` also calls a method that does not return a promise, such as `isActive('bold')`.

  New field readers: `isFocused`, `hasLegend`, `descriptions` and `characterCount` getters, and the async methods `controlAttribute(name)` and `isOptionDisabled(key)`.

  A form or field harness finds one element, so `nth(0)` returns the harness and other indexes throw.

  **Breaking change.** Your own harness subclasses now inherit these members from `ComponentHarness`: `self`, `should`, `count()`, `isAbsent()`, `nth()`, `first()`, `last()`, `all()`, `each()`, `map()`, `filter()` and `read()`. If a subclass has a member with one of these names, rename it.

## 3.0.0

### Patch Changes

- be8b3df: Type checks in package source use `@sindresorhus/is` (`isString`, `isFunction`, …) instead of `typeof`, and a lint rule keeps it that way. `@sindresorhus/is` is a new runtime dependency. `isNumber` rejects `NaN`, so a `NaN` reaching a numeric check now takes the non-number branch.

## 2.0.1

No changes in this release.

## 2.0.0

### Minor Changes

- 332f045: Built-in strings are translatable. Register a translator as `translator:main` (an object with
  `locale` and `t(message, values)`) and Submit, Reset, the ✔ and ✘ buttons' names, the file
  upload's prompts, the rich-text toolbar and the date picker's trigger name all go through it;
  without one they stay English. Each package exports its messages at `./messages`, with ids
  `formwright.<component>.<name>`, and `@ember-formwright/ember` exports `translate`, `format` and
  the `Message` and `Translator` types.

  Strings that couldn't be changed before take arguments, which win over the translator:
  `@applyLabel` and `@cancelLabel` on fields; `@dropLabel`, `@dropHint`, `@retryLabel`,
  `@removeLabel`, `@uploadingLabel` and `@rejectedLabel` on the file upload control;
  `@toolbarLabel` and `@toolLabels` on the rich-text control.

  `@ember-formwright/test-support` adds `registerTranslator` and `pseudoTranslator`, to check in a
  test that every string goes through the translator.

## 1.3.0

No changes in this release.

## 1.2.0

### Minor Changes

- 795950d: `f.state.status` names the form's state: `clean`, `dirty`, `invalid` (a submit failed
  validation) or `submitting`. The `<form>` (and a nested form's `<fieldset>`) carries it as
  `data-status`, and `FormHarness` reads it as `status`. `FormStatus` is exported for typing it.

## 1.1.0

No changes in this release.

## 1.0.0

### Major Changes

- a2ca3a6: Formwright 1.0: the successor to ember-foxy-forms, rebuilt as a v2 TypeScript addon for Ember
  6.12 LTS and 7. See MIGRATION.md for moving from ember-foxy-forms.
