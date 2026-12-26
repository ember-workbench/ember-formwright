import { createHighlighterCore, type HighlighterCore, type LanguageInput } from 'shiki/core'
import { createOnigurumaEngine } from 'shiki/engine/oniguruma'
import { loadOnce } from './load-once.ts'

/**
 * The grammars that only a few pages use, such as the server languages of idempotent submits.
 * A page loads one of them when it has a fence of that language. The Ruby and PHP grammars
 * also load the grammars that they embed (C, SQL, HTML and others), so the first load leaves
 * them out.
 */
const ON_DEMAND: Record<string, LanguageInput> = {
  ruby: () => import('shiki/langs/ruby.mjs'),
  python: () => import('shiki/langs/python.mjs'),
  php: () => import('shiki/langs/php.mjs'),
  java: () => import('shiki/langs/java.mjs'),
  kotlin: () => import('shiki/langs/kotlin.mjs'),
  csharp: () => import('shiki/langs/csharp.mjs'),
  go: () => import('shiki/langs/go.mjs'),
  yaml: () => import('shiki/langs/yaml.mjs'),
}

interface HastNode {
  tagName?: string
  properties?: { className?: unknown }
  children?: HastNode[]
}

/** The languages of the `<code class="language-…">` elements of a tree. */
function fenceLanguages(node: HastNode, found = new Set<string>()): Set<string> {
  if (node.tagName === 'code' && Array.isArray(node.properties?.className)) {
    for (const name of node.properties.className) {
      if (typeof name === 'string' && name.startsWith('language-')) found.add(name.slice(9))
    }
  }
  for (const child of node.children ?? []) fenceLanguages(child, found)
  return found
}

/**
 * A rehype plugin that loads the grammar of each fence of a page that the first load left out.
 * Put it before the Shiki plugin: Shiki needs each grammar before it colours the code.
 */
export function rehypeFenceLanguages(shiki: HighlighterCore) {
  return () => async (tree: HastNode) => {
    const loaded = new Set(shiki.getLoadedLanguages())
    const missing = [...fenceLanguages(tree)].filter(lang => lang in ON_DEMAND && !loaded.has(lang))
    if (missing.length) await shiki.loadLanguage(...missing.map(lang => ON_DEMAND[lang]!))
  }
}

/** One Shiki instance for the pages and the example frames. */
export const highlighter = loadOnce(createGuideHighlighter)

/** A new Shiki instance with the grammars that most pages use. */
export function createGuideHighlighter(): Promise<HighlighterCore> {
  return createHighlighterCore({
    themes: [import('shiki/themes/github-light.mjs'), import('shiki/themes/github-dark.mjs')],
    langs: [
      import('shiki/langs/typescript.mjs'),
      import('shiki/langs/javascript.mjs'),
      import('shiki/langs/glimmer-ts.mjs'),
      import('shiki/langs/glimmer-js.mjs'),
      import('shiki/langs/handlebars.mjs'),
      import('shiki/langs/css.mjs'),
      import('shiki/langs/html.mjs'),
      import('shiki/langs/bash.mjs'),
      import('shiki/langs/json.mjs'),
    ],
    engine: createOnigurumaEngine(() => import('shiki/wasm')),
  })
}

/** The colours of the code. The comments of github-dark are too dim on the surface of the guide. */
export const CODE_THEMES = {
  themes: { light: 'github-light', dark: 'github-dark' },
  defaultColor: 'light-dark()',
  colorReplacements: { 'github-dark': { '#6a737d': '#9da0a6' } },
} as const

export async function highlight(code: string, lang = 'glimmer-ts'): Promise<string> {
  return (await highlighter()).codeToHtml(code.trimEnd(), {
    lang,
    ...CODE_THEMES,
  })
}
