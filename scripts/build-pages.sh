#!/usr/bin/env bash
set -eo pipefail

# The API reference uses release sources in a disposable checkout.
if [[ "${GITHUB_ACTIONS:-}" != true ]]; then
  echo "Run this build in GitHub Actions. It replaces tracked files with release sources." >&2
  exit 1
fi

pnpm build
pnpm demo:build
pnpm guide:build
pnpm stories:build
tag=$(git describe --tags --abbrev=0 --match 'v*')
# A package that the tag does not have is not released. Leave it out of the reference:
# its sources need the core of main, not the core of the tag.
for pkg in packages/*/; do
  git cat-file -e "$tag:${pkg%/}" 2>/dev/null || rm -rf "$pkg"
done
git checkout "$tag" -- ':(glob)packages/*/src/**'
# A file that a released package got after the tag would build against the sources of
# the tag, and fail. Remove it, so each released package is as it was at the tag.
for pkg in $(git ls-tree -d --name-only "$tag" packages/); do
  comm -13 <(git ls-tree -r --name-only "$tag" -- "$pkg/src" | sort) \
    <(git ls-files -- "$pkg/src" | sort) | xargs -r rm --
done
# "Defined in" links point at the release's lines (packages mode only reads
# gitRevision from packageOptions). CI gates the docs on main; this renders what
# shipped, so a warning doesn't block a deploy.
node -e '
  const fs = require("node:fs"), c = JSON.parse(fs.readFileSync("typedoc.json"))
  c.packageOptions.gitRevision = process.argv[1]
  c.treatWarningsAsErrors = false
  fs.writeFileSync("typedoc.json", JSON.stringify(c))
' "$tag"
pnpm build
pnpm docs:api
cp -R docs/site _site
cp -R docs/api _site/api
# The skillsaw knowledge base (the plan) as one bundle at
# ember-workbench.dev/formwright/docs/: the viewer, each page at its old address and the
# Markdown map for agents.
npx -y @skillsaw/cli@0.6 publish tree --assets files --out _site/docs
