import Component from '@glimmer/component'
import { service } from '@ember/service'
import type RouterService from '@ember/routing/router-service'
import { modifier } from 'ember-modifier'
import type { Doc, Hit, SearchProvider, SearchQuery } from '@scribe-ts/core'
import { local } from '@scribe-ts/local'
import { CommandPalette, PaletteMachine } from '@scribe-ts/palette'
import { loadOnce } from './load-once.ts'

/** One search entry: a page (its h1), or one h2 or h3 section of it. */
export interface GuideEntry extends Doc {
  /** The URL of the page, with `#anchor` for a section. */
  id: string
  title: string
  page: string
  text: string
}

// Vite finds the pages at build time. Each one loads on the first search, not with the guide.
const PAGES = import.meta.glob<string>('./templates/**/*.md', { query: '?raw', import: 'default' })

/** Markdown to plain text: no emphasis, code ticks or link targets. */
const plain = (md: string) =>
  md
    .replace(/!?\[([^\]]*)\]\([^)]*\)/g, '$1')
    .replace(/[`*_]/g, '')
    .replace(/\s+/g, ' ')
    .trim()

/** The anchor that the guide gives a heading (as GitHub does). */
const slug = (heading: string) =>
  heading
    .toLowerCase()
    .replace(/[^\p{L}\p{N} _-]/gu, '')
    .replace(/ /g, '-')

/** A heading of a page, with the lines under it. */
interface Section {
  level: string
  title: string
  body: string[]
}

/** The h1, h2 and h3 sections of a page. The code in its fences is in none of them. */
function sectionsOf(markdown: string): Section[] {
  const sections: Section[] = []
  let fenced = false
  for (const line of markdown.split('\n')) {
    const isFence = line.startsWith('```')
    if (isFence) fenced = !fenced
    if (fenced || isFence) continue
    const heading = /^(#{1,3}) (.+)$/.exec(line)
    if (heading) sections.push({ level: heading[1]!, title: plain(heading[2]!), body: [] })
    else sections.at(-1)?.body.push(line)
  }
  return sections
}

/** The entries of one page: `path` is relative to app/templates (`search/postgres.md`). */
export function entriesOf(path: string, markdown: string): GuideEntry[] {
  const url = `/${path}`
  const seen = new Map<string, number>()
  return sectionsOf(markdown).map(({ level, title, body }, _index, [first]) => {
    // A page can repeat a heading: MiniSearch needs unique ids, and GitHub adds -1, -2.
    const base = slug(title)
    const count = seen.get(base) ?? 0
    seen.set(base, count + 1)
    const anchor = count ? `${base}-${count}` : base
    const id = level === '#' ? url : `${url}#${anchor}`
    return { id, title, page: first!.title, text: plain(body.join(' ')).slice(0, 300) }
  })
}

const loadGuide = loadOnce(async (): Promise<SearchProvider> => {
  const pages = await Promise.all(
    Object.entries(PAGES).map(async ([file, load]) =>
      entriesOf(file.replace('./templates/', ''), await load()),
    ),
  )
  const schema = { searchable: ['title', 'page', 'text'] }
  return local({ engine: 'minisearch', indexes: { guide: { schema, docs: pages.flat() } } })
})

/** The guide index as a search provider. It reads the pages on its first search. */
const guideSearch: SearchProvider = {
  name: 'guide',
  supports: [],
  async search<T extends Doc = Doc>(index: string, query: SearchQuery) {
    return (await loadGuide()).search<T>(index, query)
  },
  async multiSearch(requests) {
    return (await loadGuide()).multiSearch(requests)
  },
}

const label = (hit: Hit) => {
  const { title, page } = hit.document as GuideEntry
  return title === page ? title : `${page} › ${title}`
}

/** Scrolls to the heading `id`. The prose of a page renders after its route, so it can wait. */
function scrollWhenThere(id: string) {
  const scroll = () => {
    const heading = document.getElementById(id)
    heading?.scrollIntoView()
    return Boolean(heading)
  }
  if (scroll()) return
  const observer = new MutationObserver(() => scroll() && observer.disconnect())
  observer.observe(document.body, { childList: true, subtree: true })
  setTimeout(() => observer.disconnect(), 10_000)
}

/** The Scribe palette over the guide: ⌘K / Ctrl+K, or the search of the header, opens it. */
export default class GuidePalette extends Component {
  @service declare router: RouterService

  palette = new PaletteMachine({
    commands: [],
    search: { provider: guideSearch, index: 'guide', label, onSelect: hit => this.go(hit.id) },
  })

  async go(id: string) {
    const [path, anchor] = id.split('#')
    await this.router.transitionTo(path!)
    if (!anchor) return
    history.replaceState(history.state, '', `${location.pathname}#${anchor}`)
    scrollWhenThere(anchor)
  }

  /**
   * The search control of the shared header and footer opens this palette. On ember-workbench.dev
   * the palette of the Workbench takes its place: it searches this guide and the other tools.
   */
  listen = modifier(() => {
    const click = (event: MouseEvent) => {
      const control = (event.target as Element | null)?.closest('[data-workbench-search]')
      const shared = document.querySelector('script[src*="command-palette/boot.js"]')
      if (!control || shared || event.metaKey || event.ctrlKey || event.shiftKey) return
      event.preventDefault()
      this.palette.open()
    }
    document.addEventListener('click', click)
    return () => document.removeEventListener('click', click)
  })

  <template>
    {{! The class tells the palette of the Workbench that this guide has its own search. }}
    <span class="guide-search" hidden {{this.listen}}></span>
    <CommandPalette @palette={{this.palette}} @placeholder="Search the guide…" />
  </template>
}
