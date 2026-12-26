// Checks on the hand-written site in docs/site: run with `node --test scripts/*.test.mjs`.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { describe, it } from 'node:test'

const html = readFileSync(new URL('../docs/site/index.html', import.meta.url), 'utf8')
const sections = [...html.matchAll(/<section class="px scn" id="([^"]+)">([\s\S]*?)<\/section>/g)]

describe('docs/site sections', () => {
  it('has sections', () => assert.ok(sections.length > 0))

  for (const [, id, body] of sections) {
    it(`#${id}: its heading links to itself, so it can be shared`, () => {
      const heading = body.match(/<h2[^>]*>([\s\S]*?)<\/h2>/)?.[1] ?? ''
      assert.match(heading, new RegExp(`<a[^>]*href="#${id}"`))
    })
  }
})

describe('docs/site code blocks', () => {
  it('loads a Prism grammar for the language of each code block, so each block has colour', () => {
    // Prism's core has these grammars. A component script adds each other one.
    const loaded = new Set(['markup', 'html', 'css', 'clike', 'javascript', 'plaintext', 'text'])
    for (const [, name] of html.matchAll(/prism-([\w-]+)\.min\.js/g)) loaded.add(name)
    const blocks = [...html.matchAll(/<pre\b[^>]*>\s*<code\b([^>]*)>/g)]
    assert.ok(blocks.length > 0)
    for (const [, attrs] of blocks) {
      const lang = attrs.match(/class="language-([\w-]+)"/)?.[1]
      assert.ok(lang, `a code block names no language: <code${attrs}>`)
      assert.ok(loaded.has(lang), `no Prism grammar loads for language-${lang}`)
    }
  })
})
