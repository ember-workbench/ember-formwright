import Component from '@glimmer/component'
import type { TOC } from '@ember/component/template-only'
import { tracked } from '@glimmer/tracking'
import { on } from '@ember/modifier'
import { Button, NativeSelect, Tabs, ToggleGroup } from '@ember-joinery/ember'
import { htmlSafe } from '@ember/template'
import { Enum, is } from '@real-enums/core'
import { waitForPromise } from '@ember/test-waiters'
import { example } from '../examples/index.ts'
import { highlight } from '../highlight.ts'
import { snapshot } from '../snapshot.ts'

/** A tab of an example. */
class Tab extends Enum {
  static Preview = Tab.of('preview')
  static Template = Tab.of('template')
  static Test = Tab.of('test')

  @is() declare isTest: boolean
}

/** The colour scheme of the preview. `Auto` follows the page. */
class Scheme extends Enum {
  static Auto = Scheme.of('auto')
  static Light = Scheme.of('light')
  static Dark = Scheme.of('dark')

  @is() declare isAuto: boolean
}

const PRESETS = ['default', 'compact', 'rounded', 'brand'] as const
const SCHEMES: Scheme[] = Scheme.values

/** Shiki output for files in this repository: trusted. */
const html = (markup: string) => htmlSafe(markup)

/** The source of a tab, with its copy button. The `~` keep white space off the page. */
const ExampleCode: TOC<{
  Args: { markup: string; copied: boolean; onCopy: () => Promise<void> }
}> = <template>
  {{~#let @markup as |markup|~}}
    <div class="example-code">
      <Button @variant="outline" @size="xs" class="example-copy" {{on "click" @onCopy}}>{{if
          @copied
          "Copied ✓"
          "Copy"
        }}</Button>
      {{html markup}}
    </div>
  {{~/let~}}
</template>

interface ExampleSignature {
  Element: HTMLElement
  Args: {
    /** The file name in docs-app/app/examples, without `.gts`. */
    name: string
    title?: string
    /** Hide the live model panel, e.g. for examples where it's noise. */
    noModel?: boolean
  }
}

/**
 * A live example: the rendered form on a themed card next to its model, plus tabs with the
 * example's exact source and the harness test that covers it.
 */
export class Example extends Component<ExampleSignature> {
  @tracked tab: Tab = Tab.Preview
  @tracked preset: (typeof PRESETS)[number] = 'default'
  @tracked scheme: Scheme = Scheme.Auto
  @tracked sourceHtml = ''
  @tracked testHtml = ''
  @tracked copied = false

  example = example(this.args.name)
  model = this.example.module.createModel()
  presets = PRESETS
  schemes = SCHEMES

  constructor(owner: unknown, args: ExampleSignature['Args']) {
    super(owner as never, args)
    void waitForPromise(this.load())
  }

  async load() {
    const [source, test] = await Promise.all([
      highlight(this.example.source),
      this.example.test ? highlight(this.example.test) : Promise.resolve(''),
    ])
    if (this.isDestroying) return
    this.sourceHtml = source
    this.testHtml = test
  }

  get Preview() {
    return this.example.module.default
  }

  get json() {
    return JSON.stringify(snapshot(this.model), null, 2)
  }

  get schemeAttr() {
    return this.scheme.isAuto ? undefined : this.scheme.value
  }

  get id() {
    return `example-${this.args.name}`
  }

  select = (value: string) => (this.tab = Tab.valueFor(value) ?? Tab.Preview)
  setPreset = (value: string) => (this.preset = PRESETS.find(p => p === value) ?? 'default')
  // A single toggle group gives '' when the pressed item is pressed again: keep the scheme.
  setScheme = (value: string) => (this.scheme = Scheme.valueFor(value) ?? this.scheme)

  copy = async () => {
    const text = this.tab.isTest ? (this.example.test ?? '') : this.example.source
    try {
      await navigator.clipboard.writeText(text)
    } catch {
      return // A page with no HTTPS has no clipboard, and the reader can refuse it.
    }
    this.copied = true
    setTimeout(() => (this.copied = false), 1500)
  }

  <template>
    <Tabs
      @as="figure"
      @value={{this.tab.value}}
      @onValueChange={{this.select}}
      class="example"
      id={{this.id}}
      data-test-example={{@name}}
      ...attributes
      as |t|
    >
      <figcaption class="example-bar">
        <span class="example-title">{{if @title @title @name}}</span>
        <t.List class="example-tabs" aria-label="Example views">
          <t.Trigger @value="preview">Preview</t.Trigger>
          <t.Trigger @value="template">Template</t.Trigger>
          {{#if this.example.test}}
            <t.Trigger @value="test">Test</t.Trigger>
          {{/if}}
        </t.List>
      </figcaption>

      <t.Content @value="preview" class="example-panel">
        <div class="example-tools">
          <label class="example-theme">
            Theme
            <NativeSelect
              @size="sm"
              @value={{this.preset}}
              @onValueChange={{this.setPreset}}
              as |s|
            >
              {{#each this.presets as |preset|}}
                <s.Option @value={{preset}}>{{preset}}</s.Option>
              {{/each}}
            </NativeSelect>
          </label>
          <ToggleGroup
            @type="single"
            @variant="outline"
            @size="sm"
            @spacing={{0}}
            @value={{this.scheme.value}}
            @onValueChange={{this.setScheme}}
            aria-label="Colour scheme"
            as |g|
          >
            {{#each this.schemes as |scheme|}}
              <g.Item @value={{scheme.value}}>{{scheme.value}}</g.Item>
            {{/each}}
          </ToggleGroup>
        </div>
        <div class="example-stage">
          <div class="example-preview fw-preset-{{this.preset}}" data-fw-scheme={{this.schemeAttr}}>
            <this.Preview @model={{this.model}} />
          </div>
          {{#unless @noModel}}
            <div class="example-model">
              <span class="example-model-label">The model, live</span>
              <pre>{{this.json}}</pre>
            </div>
          {{/unless}}
        </div>
      </t.Content>

      <t.Content @value="template" class="example-panel">
        <ExampleCode @markup={{this.sourceHtml}} @copied={{this.copied}} @onCopy={{this.copy}} />
      </t.Content>

      {{#if this.example.test}}
        <t.Content @value="test" class="example-panel">
          <ExampleCode @markup={{this.testHtml}} @copied={{this.copied}} @onCopy={{this.copy}} />
        </t.Content>
      {{/if}}
    </Tabs>
  </template>
}
