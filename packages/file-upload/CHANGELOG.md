# @ember-formwright/file-upload

## 4.5.0

### Patch Changes

- 58d4ef3: Fixes for the `file` and `files` controls:

  - `file`: a new choice replaces an upload that still runs or that failed. Before, a slow first
    upload replaced the file that the user chose last.
  - A failed upload shows "Upload failed" when the error has no message. Before, a `Response` from
    `file.upload()` showed as "[object Response]".
  - A disabled or readonly field hides the Retry and remove buttons of a failed upload.
  - `accepts` takes each file for `*` and `*/*`.
  - `formatSize` shows "1 MB", not "1,000 kB", for a size that rounds up to the next unit.

- Updated dependencies [bf501d2]
- Updated dependencies [ada0b91]
  - @ember-formwright/ember@4.5.0
  - @ember-formwright/test-support@4.5.0

## 4.4.0

### Minor Changes

- 6fc0275: Icons for the built-in buttons. Each button has a role (`submit`, `reset`, `commit`, `cancel`,
  `list-add`, `list-remove`, `list-up`, `list-down`, `file-remove`, `file-retry`). Register one
  icon for each role with `registerButtonIcons(owner, icons)`, and every form shows it. `@icon` on
  `<f.Submit>`, `<f.Reset>` or `<f.Button>` changes one button. `ButtonIcon` draws the same icon
  in a button that you write. Without registered icons, nothing changes.

### Patch Changes

- Updated dependencies [6fc0275]
  - @ember-formwright/ember@4.4.0
  - @ember-formwright/test-support@4.4.0

## 4.3.0

### Patch Changes

- b530af8: The harnesses of the controls read more without raw DOM queries. `FileUploadHarness` has `prompt`, `dropText`, `acceptText`, `isDragging`, `progressLabel`, `canRemove`, `sizeOf()`, `kindOf()`, `dragEnter()`, `dragLeave()` and `clickDropzone()`. `RichTextHarness` has `toolbarLabel`, `toolLabels` and `toolGroupCount`. `DatePickerHarness` has `isDaySelected()` and `isRangeStart()`.
- Updated dependencies [b530af8]
  - @ember-formwright/test-support@4.3.0
  - @ember-formwright/ember@4.3.0

## 4.2.0

### Patch Changes

- 0a9039c: The homepage and the docs links are now on https://ember-workbench.dev/.
- Updated dependencies [0a9039c]
- Updated dependencies [e2b93de]
- Updated dependencies [b77da3a]
- Updated dependencies [87f319d]
  - @ember-formwright/ember@4.2.0
  - @ember-formwright/test-support@4.2.0

## 4.1.0

### Patch Changes

- Updated dependencies [af82ccc]
- Updated dependencies [1ca327e]
  - @ember-formwright/ember@4.1.0
  - @ember-formwright/test-support@4.1.0

## 4.0.1

### Patch Changes

- 4123c2f: Publish through OIDC trusted publishing only, with the Ember Workbench release kit. Each version from this release on has npm provenance.
- Updated dependencies [4123c2f]
  - @ember-formwright/ember@4.0.1
  - @ember-formwright/test-support@4.0.1

## 4.0.0

### Patch Changes

- Updated dependencies [3f8a53f]
  - @ember-formwright/test-support@4.0.0
  - @ember-formwright/ember@4.0.0

## 3.0.0

### Patch Changes

- 5728ade: Doc comments on each control's signature, `formatSize`, `nativeDateLibrary`, `FormatOptions`, `EnumMember`, `EnumOptionsFilter` and the harness members that had none, which now show in editors and in the API reference at https://joegaudet.com/ember-formwright/api/. `@ember-formwright/layouts` now exports `ActionsSignature`, the type of the `Actions` bar.
- be8b3df: Type checks in package source use `@sindresorhus/is` (`isString`, `isFunction`, …) instead of `typeof`, and a lint rule keeps it that way. `@sindresorhus/is` is a new runtime dependency. `isNumber` rejects `NaN`, so a `NaN` reaching a numeric check now takes the non-number branch.
- Updated dependencies [28aa7fd]
- Updated dependencies [be8b3df]
  - @ember-formwright/ember@3.0.0
  - @ember-formwright/test-support@3.0.0

## 2.0.1

### Patch Changes

- Updated dependencies [194ca7f]
  - @ember-formwright/ember@2.0.1
  - @ember-formwright/test-support@2.0.1

## 2.0.0

### Major Changes

- 199233b: Fields type their control against their path. `@control` must be a control that stores what the
  path holds, and a field takes only its control's args, typed for that path. `ControlSignature`
  is split into the wiring every control gets and its own args, and registered names are declared
  in `FormwrightControls` (or `FormwrightChoiceControls<T>`, for controls whose value follows the
  path). The add-ons declare their default names. See MIGRATION.md.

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

### Patch Changes

- Updated dependencies [332f045]
- Updated dependencies [199233b]
  - @ember-formwright/ember@2.0.0
  - @ember-formwright/test-support@2.0.0

## 1.3.0

### Minor Changes

- 5db314e: New package: `file` and `files` controls on ember-file-upload 10. A drop zone around a native
  file input, with the chosen files listed by name and size. Without `@upload` the field stores
  `File`s; with it, each file uploads as it is chosen, with progress, and the field stores what
  the upload resolves to. `@accept` filters the picker and drops. `FileUploadHarness` (from
  `@ember-formwright/file-upload/test-support`) selects, drops, removes and waits for uploads,
  and `theme.css` follows the Formwright theme.

### Patch Changes

- Updated dependencies [aad9026]
- Updated dependencies [abc6560]
  - @ember-formwright/ember@1.3.0
  - @ember-formwright/test-support@1.3.0
