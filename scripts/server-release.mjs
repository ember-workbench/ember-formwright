// The release of the server packages of other languages (WI-14 of the plan). A tag releases one
// language: php/v0.1.0, java/v0.1.0, dotnet/v0.1.0, or go/idempotency/v0.1.0 (Go names the tag
// of a module after its folder). The gem and the PyPI package have no tag of their own:
// release.yml of the Workbench release kit publishes them on the v* tag.
//
//   node scripts/server-release.mjs check <tag>   checks the tag, and prints language= and version=
//                                                  for $GITHUB_OUTPUT
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

const read = path => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')

/**
 * The tag prefix of each language, and where its version is. PHP and Go have no version in
 * their files: Packagist and the Go module proxy read the version from the tag.
 */
export const PACKAGES = {
  php: { tag: 'php/' },
  java: {
    tag: 'java/',
    version: () => read('java/build.gradle.kts'),
    pattern: /^\s*version = "([^"]+)"/m,
  },
  dotnet: {
    tag: 'dotnet/',
    version: () => read('dotnet/Directory.Build.props'),
    pattern: /<Version>([^<]+)<\/Version>/,
  },
  go: { tag: 'go/idempotency/' },
}

/** The language and the version of a release tag. */
export function parseTag(tag) {
  for (const [language, entry] of Object.entries(PACKAGES)) {
    const match =
      tag.startsWith(entry.tag) &&
      /^v(\d+\.\d+\.\d+(?:-[\w.]+)?)$/.exec(tag.slice(entry.tag.length))
    if (match) return { language, version: match[1] }
  }
  throw new Error(`${tag} is not a release tag of a server package`)
}

/** The version in the files of a package, or null when the tag is the version. */
export function versionOf(language) {
  const entry = PACKAGES[language]
  if (!entry.version) return null
  const match = entry.pattern.exec(entry.version())
  if (!match) throw new Error(`No version found for ${language}`)
  return match[1]
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const [command, tag] = process.argv.slice(2)
  if (command !== 'check' || !tag) {
    console.error('Usage: node scripts/server-release.mjs check <tag>')
    process.exit(2)
  }
  const { language, version } = parseTag(tag)
  const files = versionOf(language)
  if (files !== null && files !== version) {
    console.error(`::error::${tag} releases ${version}, but the ${language} package is ${files}`)
    process.exit(1)
  }
  console.log(`language=${language}`)
  console.log(`version=${version}`)
}
