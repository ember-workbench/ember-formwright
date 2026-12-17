import { isNumber } from '@sindresorhus/is'
import Component from '@glimmer/component'
import type Owner from '@ember/owner'
import type { TOC } from '@ember/component/template-only'
import { tracked } from '@glimmer/tracking'
import { on } from '@ember/modifier'
import { fn } from '@ember/helper'
import { service } from '@ember/service'
import { associateDestroyableChild } from '@ember/destroyable'
import { guidFor } from '@ember/object/internals'
import FileDropzone from 'ember-file-upload/components/file-dropzone'
import type { Queue, UploadFile } from 'ember-file-upload'
import type FileQueueService from 'ember-file-upload/services/file-queue'
import {
  ButtonIcon,
  buttonIcon,
  registerControl,
  labelOf,
  translate,
  type ControlSignature,
  type OwnArgs,
  type ItemOf,
  type OptionAccessor,
} from '@ember-formwright/ember'
import { messages } from './messages.ts'

/** Uploads a file the user chose, and resolves with what the field stores (an id, a URL, ...). */
export type UploadFn = (file: UploadFile) => Promise<unknown>

/** The signature of the `file` and `files` controls. */
export interface FileUploadControlSignature {
  /** A wrapper around the drop zone and the file list, carrying the control's hooks. */
  Element: HTMLDivElement
  Args: ControlSignature['Args'] & {
    /** Names a stored value that isn't a `File` (what `@upload` resolved to). */
    optionLabel?: OptionAccessor
    /** Formats file sizes. Default the browser's locale. */
    locale?: string
    /** The file types to offer, as for `<input accept>`: `.pdf`, `image/*`, `text/csv`, ... */
    accept?: string
    /**
     * Uploads each chosen file straight away; the field stores what it resolves to. Without it,
     * the field stores the `File` itself.
     */
    upload?: UploadFn
    /** The drop zone's call to action. Default "Choose a file" or "Choose files". */
    prompt?: string
    /** Shown while files are dragged over the drop zone. Default "Drop to add". */
    dropLabel?: string
    /** Follows the prompt where files can be dropped. Default "or drop here". */
    dropHint?: string
    /** The message for dropped files `@accept` turned away. Default "Not an accepted type: …". */
    rejectedLabel?: (names: string) => string
    /** A file's remove button's accessible name. Default "Remove <name>". */
    removeLabel?: (name: string) => string
    /** An upload's progress bar's accessible name. Default "Uploading <name>". */
    uploadingLabel?: (name: string) => string
    /** The button that retries a failed upload. Default "Retry". */
    retryLabel?: string
  }
}

/** A chosen file that is uploading, or whose upload failed. */
class Upload {
  @tracked failed = false
  @tracked error: string | undefined
  readonly file: UploadFile

  constructor(file: UploadFile) {
    this.file = file
  }
}

interface Item {
  value: unknown
  name: string
  size: string | undefined
  kind: string
}

function asArray(value: unknown): unknown[] {
  if (Array.isArray(value)) return value
  return value === null || value === undefined ? [] : [value]
}

function matchesPattern(name: string, type: string, pattern: string): boolean {
  if (!pattern) return false
  if (pattern.startsWith('.')) return name.endsWith(pattern)
  if (pattern.endsWith('/*')) return type.startsWith(pattern.slice(0, -1))
  return type === pattern
}

/** Whether `file` matches an `accept` list, as the browser's file picker would filter it. */
export function accepts(file: File, accept: string | undefined): boolean {
  if (!accept?.trim()) return true
  const name = file.name.toLowerCase()
  const type = file.type.toLowerCase()
  return accept.split(',').some(raw => matchesPattern(name, type, raw.trim().toLowerCase()))
}

/** "PDF", "PNG", ... from a file name; "FILE" when there is no extension. */
function kindOf(name: string): string {
  const dot = name.lastIndexOf('.')
  return dot > 0 && dot < name.length - 1 ? name.slice(dot + 1, dot + 5).toUpperCase() : 'FILE'
}

const UNITS = ['byte', 'kilobyte', 'megabyte', 'gigabyte'] as const

/** A file size for people, in decimal units: "512 bytes", "1.5 kB", "2 MB". */
export function formatSize(bytes: number, locale?: string): string {
  let size = bytes
  let unit = 0
  while (size >= 1000 && unit < UNITS.length - 1) {
    size /= 1000
    unit++
  }
  return new Intl.NumberFormat(locale, {
    style: 'unit',
    unit: UNITS[unit],
    unitDisplay: unit ? 'short' : 'long',
    maximumFractionDigits: unit ? 1 : 0,
  }).format(size)
}

interface DropzoneLabelSignature {
  Args: {
    id: string
    active: boolean
    supported: boolean
    prompt: string
    dropLabel: string
    dropHint: string
    accept: string | undefined
  }
}

const DropzoneLabel: TOC<DropzoneLabelSignature> = <template>
  <label class="fw-dropzone-label" for={{@id}}>
    <svg class="fw-dropzone-icon" viewBox="0 0 24 24" width="22" height="22" aria-hidden="true">
      <path
        d="M12 16V4m0 0-4.5 4.5M12 4l4.5 4.5M4 15v3a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-3"
        fill="none"
        stroke="currentColor"
        stroke-width="1.8"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
    </svg>
    <span class="fw-dropzone-text">
      {{#if @active}}
        <strong>{{@dropLabel}}</strong>
      {{else}}
        <strong class="fw-dropzone-prompt">{{@prompt}}</strong>
        {{#if @supported}}<span> {{@dropHint}}</span>{{/if}}
      {{/if}}
    </span>
    {{#if @accept}}
      <span class="fw-dropzone-accept">{{@accept}}</span>
    {{/if}}
  </label>
</template>

interface RemoveButtonSignature {
  Args: { name: string; label: string; hasIcon: boolean; onClick: () => void }
}

const RemoveButton: TOC<RemoveButtonSignature> = <template>
  <button
    type="button"
    class="fw-file-remove"
    aria-label={{@label}}
    data-test-fw-remove={{@name}}
    {{on "click" @onClick}}
  >{{#if @hasIcon}}<ButtonIcon @role="file-remove" />{{else}}×{{/if}}</button>
</template>

interface StoredFileSignature {
  Args: {
    item: Item
    locked: boolean
    hasRemoveIcon: boolean
    removeLabel: string
    onRemove: () => void
  }
}

const StoredFile: TOC<StoredFileSignature> = <template>
  <li class="fw-file" data-test-fw-file={{@item.name}}>
    <span class="fw-file-kind" aria-hidden="true">{{@item.kind}}</span>
    <span class="fw-file-name">{{@item.name}}</span>
    {{#if @item.size}}<span class="fw-file-size">{{@item.size}}</span>{{/if}}
    {{#unless @locked}}
      <RemoveButton
        @name={{@item.name}}
        @label={{@removeLabel}}
        @hasIcon={{@hasRemoveIcon}}
        @onClick={{@onRemove}}
      />
    {{/unless}}
  </li>
</template>

interface UploadEntrySignature {
  Args: {
    upload: Upload
    kind: string
    size: string
    hasRemoveIcon: boolean
    removeLabel: string
    uploadingLabel: string
    retryLabel: string
    onRetry: () => void
    onDismiss: () => void
  }
}

const UploadEntry: TOC<UploadEntrySignature> = <template>
  <li
    class="fw-file fw-file--{{if @upload.failed 'failed' 'uploading'}}"
    data-test-fw-file={{@upload.file.name}}
    data-test-fw-upload-state={{if @upload.failed "failed" "uploading"}}
  >
    <span class="fw-file-kind" aria-hidden="true">{{@kind}}</span>
    <span class="fw-file-name">{{@upload.file.name}}</span>
    {{#if @upload.failed}}
      <span class="fw-file-error" data-test-fw-upload-error>{{@upload.error}}</span>
      <button
        type="button"
        class="fw-file-retry"
        data-test-fw-retry={{@upload.file.name}}
        {{on "click" @onRetry}}
      ><ButtonIcon @role="file-retry" />{{@retryLabel}}</button>
      <RemoveButton
        @name={{@upload.file.name}}
        @label={{@removeLabel}}
        @hasIcon={{@hasRemoveIcon}}
        @onClick={{@onDismiss}}
      />
    {{else}}
      <span class="fw-file-size">{{@size}}</span>
      <progress
        class="fw-file-progress"
        max="100"
        value={{@upload.file.progress}}
        aria-label={{@uploadingLabel}}
      ></progress>
    {{/if}}
  </li>
</template>

/**
 * A Formwright control for choosing files: a native file input inside an ember-file-upload drop
 * zone, and the list of chosen files with a remove button each. `file` stores one, `files` an
 * array. With `@upload`, each file is uploaded as it is chosen and the field stores the result.
 */
export class FileUploadControl extends Component<FileUploadControlSignature> {
  @service('file-queue') declare fileQueue: FileQueueService

  @tracked uploads: readonly Upload[] = []
  /** Dropped files that `@accept` turned away, so the user knows why nothing happened. */
  @tracked rejected: readonly string[] = []

  readonly queue: Queue

  constructor(owner: Owner, args: FileUploadControlSignature['Args']) {
    super(owner, args)
    // A queue per control, so files never mix with another field's (or the app's own).
    this.queue = this.fileQueue.findOrCreate(`formwright:${guidFor(this)}`)
    associateDestroyableChild(this, this.queue)
  }

  get multiple(): boolean {
    return false
  }

  get locked(): boolean {
    return Boolean(this.args.disabled || this.args.readonly)
  }

  get prompt(): string {
    return (
      this.args.prompt ??
      translate(this, this.multiple ? messages.chooseFiles : messages.chooseFile)
    )
  }

  get dropLabel(): string {
    return this.args.dropLabel ?? translate(this, messages.dropToAdd)
  }

  get dropHint(): string {
    return this.args.dropHint ?? translate(this, messages.orDropHere)
  }

  /** The app's icon for Remove; without one, the button keeps its × character. */
  get hasRemoveIcon(): boolean {
    return Boolean(buttonIcon(this, 'file-remove'))
  }

  get retryLabel(): string {
    return this.args.retryLabel ?? translate(this, messages.retry)
  }

  get rejectedText(): string {
    const names = this.rejected.join(', ')
    return this.args.rejectedLabel?.(names) ?? translate(this, messages.notAccepted, { names })
  }

  removeLabel = (name: string): string =>
    this.args.removeLabel?.(name) ?? translate(this, messages.remove, { name })

  uploadingLabel = (name: string): string =>
    this.args.uploadingLabel?.(name) ?? translate(this, messages.uploading, { name })

  get isUploading(): boolean {
    return this.uploads.some(upload => !upload.failed)
  }

  /** What the field stores, as list items: name, size and a short type badge. */
  get items(): Item[] {
    return asArray(this.args.value).map(value => {
      const name = this.nameOf(value)
      const size = (value as { size?: unknown } | null)?.size
      return {
        value,
        name,
        size: isNumber(size) ? formatSize(size, this.args.locale) : undefined,
        kind: kindOf(name),
      }
    })
  }

  get hasList(): boolean {
    return this.items.length > 0 || this.uploads.length > 0
  }

  nameOf = (value: unknown): string =>
    value instanceof File ? value.name : labelOf(value, this.args.optionLabel)

  kindOf = kindOf

  sizeOf = (file: UploadFile): string => formatSize(file.size, this.args.locale)

  /** Runs for both the picker and the drop zone: what the queue may take. */
  filter = (file: File, _files: File[], index: number): boolean => {
    if (this.locked) return false
    if (!this.multiple && index > 0) return false
    return accepts(file, this.args.accept)
  }

  onDrop = (files: UploadFile[], transfer: { files: File[] }): void => {
    // The drop zone hands over what passed the filter; tell the user about the rest.
    const taken = new Set(files.map(file => file.file))
    this.rejected = this.locked
      ? []
      : transfer.files
          .filter((file, i) => !taken.has(file) && (this.multiple || i === 0))
          .map(file => file.name)
    this.take(files)
  }

  onSelect = (files: UploadFile[]): void => {
    this.rejected = []
    this.take(files)
  }

  take(files: UploadFile[]): void {
    if (!files.length) return
    const upload = this.args.upload
    if (!upload) {
      for (const file of files) this.queue.remove(file)
      this.store(files.map(file => file.file))
      return
    }
    const fresh = files.map(file => new Upload(file))
    this.uploads = [...this.uploads, ...fresh]
    for (const entry of fresh) void this.send(entry, upload)
  }

  async send(entry: Upload, upload: UploadFn): Promise<void> {
    entry.failed = false
    entry.error = undefined
    try {
      const result = await upload(entry.file)
      if (this.isDestroying) return
      this.uploads = this.uploads.filter(u => u !== entry)
      this.queue.remove(entry.file)
      this.store([result])
    } catch (error) {
      if (this.isDestroying) return
      entry.failed = true
      entry.error =
        error instanceof Error
          ? error.message
          : String(error ?? translate(this, messages.uploadFailed))
    }
  }

  store(values: unknown[]): void {
    if (this.multiple) this.args.onChange([...asArray(this.args.value), ...values])
    else this.args.onChange(values[values.length - 1] ?? null)
  }

  remove = (value: unknown): void => {
    if (this.locked) return
    if (this.multiple) this.args.onChange(asArray(this.args.value).filter(v => v !== value))
    else this.args.onChange(null)
  }

  retry = (entry: Upload): void => {
    if (this.args.upload) void this.send(entry, this.args.upload)
  }

  dismiss = (entry: Upload): void => {
    this.uploads = this.uploads.filter(u => u !== entry)
    this.queue.remove(entry.file)
  }

  <template>
    <div
      class="fw-file-control{{if this.multiple ' fw-file-control--multiple'}}"
      data-test-fw-control={{@type}}
      data-fw-name={{@name}}
      data-uploading={{if this.isUploading ""}}
      aria-busy={{if this.isUploading "true"}}
      ...attributes
    >
      <FileDropzone
        class="fw-dropzone"
        @queue={{this.queue}}
        @multiple={{this.multiple}}
        @filter={{this.filter}}
        @onDrop={{this.onDrop}}
        data-test-fw-dropzone
        as |dropzone|
      >
        <div
          class="fw-dropzone-body"
          data-active={{if dropzone.active ""}}
          data-disabled={{if this.locked ""}}
        >
          <input
            id={{@id}}
            class="fw-control fw-file-input"
            type="file"
            name={{@name}}
            accept={{@accept}}
            multiple={{this.multiple}}
            disabled={{this.locked}}
            required={{@required}}
            aria-label={{@label}}
            aria-invalid={{if @invalid "true"}}
            aria-describedby={{@describedBy}}
            {{this.queue.selectFile filter=this.filter onFilesSelected=this.onSelect}}
          />
          {{! A second way to open the picker; the input above is named by the field's label. }}
          <DropzoneLabel
            @id={{@id}}
            @active={{dropzone.active}}
            @supported={{dropzone.supported}}
            @prompt={{this.prompt}}
            @dropLabel={{this.dropLabel}}
            @dropHint={{this.dropHint}}
            @accept={{@accept}}
          />
        </div>
      </FileDropzone>

      {{#if this.rejected.length}}
        <p class="fw-file-rejected" role="status" data-test-fw-file-rejected>
          {{this.rejectedText}}
        </p>
      {{/if}}

      {{#if this.hasList}}
        <ul class="fw-file-list">
          {{#each this.items as |item|}}
            <StoredFile
              @item={{item}}
              @locked={{this.locked}}
              @hasRemoveIcon={{this.hasRemoveIcon}}
              @removeLabel={{this.removeLabel item.name}}
              @onRemove={{fn this.remove item.value}}
            />
          {{/each}}
          {{#each this.uploads as |upload|}}
            <UploadEntry
              @upload={{upload}}
              @kind={{this.kindOf upload.file.name}}
              @size={{this.sizeOf upload.file}}
              @hasRemoveIcon={{this.hasRemoveIcon}}
              @removeLabel={{this.removeLabel upload.file.name}}
              @uploadingLabel={{this.uploadingLabel upload.file.name}}
              @retryLabel={{this.retryLabel}}
              @onRetry={{fn this.retry upload}}
              @onDismiss={{fn this.dismiss upload}}
            />
          {{/each}}
        </ul>
      {{/if}}
    </div>
  </template>
}

/** The same control, storing an array: of `File`s, or of what `@upload` resolves to. */
export class FileUploadMultipleControl extends FileUploadControl {
  override get multiple(): boolean {
    return true
  }
}

/**
 * Makes `@control="file"` and `@control="files"` available to every form. Call once, e.g. in
 * app.ts.
 */
export function registerFileUploadControls({
  single = 'file',
  multiple = 'files',
}: { single?: string; multiple?: string } = {}): void {
  registerControl(single, FileUploadControl)
  registerControl(multiple, FileUploadMultipleControl)
}

type FileUploadArgs = OwnArgs<FileUploadControlSignature>

declare module '@ember-formwright/ember' {
  interface FormwrightChoiceControls<T> {
    /**
     * `registerFileUploadControls()`'s default names; declare yours if you pass others. A
     * file field stores a `File`, or what `@upload` resolves to, so it follows its path.
     */
    // shortcut: `@upload`'s result isn't checked against the path; type `UploadFn` by it if
    // the field ever forwards `@upload`.
    file: ControlSignature<NonNullable<T> | null, FileUploadArgs, HTMLDivElement>
    files: ControlSignature<ItemOf<T>[], FileUploadArgs, HTMLDivElement>
  }
}
