import type { TOC } from '@ember/component/template-only'
import { tracked } from '@glimmer/tracking'
import { on } from '@ember/modifier'
import type { UploadFile } from 'ember-file-upload'
import { ButtonIcon } from '@ember-formwright/ember'

/** A chosen file that is uploading, or whose upload failed. */
export class Upload {
  @tracked failed = false
  @tracked error: string | undefined
  readonly file: UploadFile

  constructor(file: UploadFile) {
    this.file = file
  }
}

export interface Item {
  value: unknown
  name: string
  size: string | undefined
  kind: string
}

interface DropzoneLabelSignature {
  Args: {
    inputId: string
    active: boolean
    supported: boolean
    prompt: string
    dropLabel: string
    dropHint: string
    accept: string | undefined
  }
}

export const DropzoneLabel: TOC<DropzoneLabelSignature> = <template>
  <label class="fw-dropzone-label" for={{@inputId}}>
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

export const StoredFile: TOC<StoredFileSignature> = <template>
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
    locked: boolean
    hasRemoveIcon: boolean
    removeLabel: string
    uploadingLabel: string
    retryLabel: string
    onRetry: () => void
    onDismiss: () => void
  }
}

export const UploadEntry: TOC<UploadEntrySignature> = <template>
  <li
    class="fw-file fw-file--{{if @upload.failed 'failed' 'uploading'}}"
    data-test-fw-file={{@upload.file.name}}
    data-test-fw-upload-state={{if @upload.failed "failed" "uploading"}}
  >
    <span class="fw-file-kind" aria-hidden="true">{{@kind}}</span>
    <span class="fw-file-name">{{@upload.file.name}}</span>
    {{#if @upload.failed}}
      <span class="fw-file-error" data-test-fw-upload-error>{{@upload.error}}</span>
      {{#unless @locked}}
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
      {{/unless}}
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
