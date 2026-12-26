import { PageNav } from 'kolay/components'
import BasicDropdownWormhole from 'ember-basic-dropdown/components/basic-dropdown-wormhole'
import WorkbenchHeader from 'docs-app/components/workbench-header'
import WorkbenchFooter from 'docs-app/components/workbench-footer'
import GuidePalette from 'docs-app/guide-palette'

/** On phones the contents start collapsed, so the page isn't pushed below the fold. */
const WIDE = typeof matchMedia === 'function' && matchMedia('(min-width: 861px)').matches

const TITLES: Record<string, string> = {
  api: 'API reference',
  'built in controls': 'Built-in controls',
}

/** "custom-controls" → "Custom controls" */
function title(name: string): string {
  const key = name.replace(/\.md$/, '').replaceAll('-', ' ')
  if (TITLES[key]) return TITLES[key]
  const words = name.replace(/\.md$/, '').replaceAll('-', ' ')
  return words.charAt(0).toUpperCase() + words.slice(1)
}

<template>
  <WorkbenchHeader />
  <GuidePalette />

  <div class="guide-layout">
    <details class="guide-sidebar" open={{WIDE}}>
      <summary>Contents</summary>
      <PageNav>
        <:page as |x|>
          <x.Link>{{title x.page.name}}</x.Link>
        </:page>
        <:collection as |x|>
          {{title x.collection.name}}
        </:collection>
      </PageNav>
    </details>

    <main class="guide-main">
      {{outlet}}
    </main>
  </div>

  <WorkbenchFooter />
  <BasicDropdownWormhole />
</template>
