# File upload

`@ember-formwright/file-upload` adds `file` and `files`: a drop zone around a native file
input, and the list of chosen files. It uses
[ember-file-upload](https://ember-file-upload.pages.dev) 10.

```bash
npm install @ember-formwright/file-upload ember-file-upload
```

Or copy the source into your app, so that you can change it
([Copy the source](../getting-started/copy.md)):

```bash
npx ember-formwright add file-upload
```

```ts
// app/app.ts
import { registerFileUploadControls } from '@ember-formwright/file-upload'
import '@ember-formwright/file-upload/theme.css' // optional: follows the Formwright theme

registerFileUploadControls() // @control="file" and @control="files"
```

The package types these names for Glint: which paths each fits, and which args it takes. If
you register under other names, [declare them](./custom-controls.md#use-it-pass-it-or-register-it).

## Choosing files

`file` stores one `File` (or `null`). `files` stores an array of them. Choose files with the
button, or drop them on the zone. The list shows each chosen file with its size and a remove
button. The list comes from the field's value, so reset and rollback put back what was there.

`field.Control` passes `@accept` to the input as `accept`. The drop zone applies the same
filter, for example `.pdf`, `image/*` or `text/csv`. If the zone rejects a dropped file, the
file's name shows under the zone. `@prompt` changes the zone's call to action. The other strings
go through your translator, or take arguments (see
[Translation](../internationalization/translation.md)).

<Example @name="controls-file-upload" @title="file and files" />

The field connects the input like any other control. The input gets its id, so `<label for>`
names it and focus goes to it. It also gets `name`, `required`, `aria-invalid` and
`aria-describedby`. `@disabled` and `@readonly` both disable it and hide the Retry and remove
buttons.

## Uploading as files are chosen

Give the control `@upload`. This function receives each file as ember-file-upload's
`UploadFile`. It returns a promise of the value that the field stores, such as an id or a URL.
Until the promise settles, the list shows the file with a progress bar (`file.progress`, which
`file.upload(url)` updates). If the upload fails, the list marks the file as failed and shows
the error's message. The field stores nothing for it, and the user can retry or remove it. In a
`file` field, a new choice replaces an upload that still runs or that failed.

```ts
const upload: UploadFn = async file => {
  const response = await file.upload('/api/attachments')
  return response.json() // e.g. { id: 7, name: 'notes.pdf', url: '...' }
}
```

The list names a stored value with `@optionLabel` (or its `label` or `name`), as inline mode
does. Give the field a `@format` for anything else.

<Example @name="controls-file-upload-upload" @title="Upload on choose" />

<div class="callout">

**Submitting while files upload.** The form does not wait for uploads. A file is in the value
only after its upload finishes. While any upload runs, the control has `data-uploading` and
`aria-busy="true"`. Validate that the value has what you need. Or disable your submit button
while an upload runs.

</div>

## Testing

`FileUploadHarness`, from `@ember-formwright/file-upload/test-support`, adds `select(...files)`,
`drop(...files)`, `remove(name)`, `retry(name)`, `waitForUploads()`, and `files`, `uploading`,
`failed` and `rejected` to [`FieldHarness`](../going-further/testing.md#field-harnesses).
`select` and `drop` do not wait for `@upload`. To wait, call `waitForUploads()`.

```ts
await form.resume.select(new File(['%PDF'], 'cv.pdf', { type: 'application/pdf' }))
await form.attachments.drop(photo)
await form.attachments.waitForUploads()
await form.attachments.read('files').should.eql(['cv.pdf', 'photo.png'])
```

<div class="callout">

**Known limits**

- The control resets the file input after each choice, so the user can choose the same file
  twice. The input does not take part in a native `<form>` submit. The control sets
  `data-fw-name` to the field's path.
- The control does not cancel uploads when the field goes away. It discards their results.
- The drop zone accepts only files that the user drags from the desktop. It does not accept
  images dragged from another page.

</div>
