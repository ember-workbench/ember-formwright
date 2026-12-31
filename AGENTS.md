# Formwright

Contributor guide: [CONTRIBUTING.md](CONTRIBUTING.md). Gates are in its "The gate" section; run
them, don't assume them.

## Skillsaw

When working in this repository, use the Skillsaw skills that apply to your task.
Follow the [Skillsaw setup](CONTRIBUTING.md#skillsaw-setup) in a fresh checkout.

<!-- prettier-ignore-start -->

<!-- skillsaw:start -->
## skillsaw skills

This repo uses the skillsaw skills. Each skill is a folder with a `SKILL.md` file.

- Skills: `.agents/skills/<name>/SKILL.md`. Read the file of a skill before you do its task.
- Rules: `.agents/rules/*.md`. Obey each rule in all work.
- Procedures: `.agents/procedures/*.md`. Read one only when a skill names it.
- Each skill starts with an interview. Ask only the questions that the repo does not answer.
- After an install, do the `.agents/skills/configure/SKILL.md` skill one time: it sets the
  livery, the folders and the issue tracker of the repo.
<!-- skillsaw:end -->

<!-- prettier-ignore-end -->

## Keep the website in sync

The site at `docs/site/` is hand-written HTML, not generated. When a change touches anything it
shows (packages, controls, arguments, an API used in one of its snippets), update `docs/site/`
in the same PR. The live demo is `test-app/app`.

## Keep the guide in sync

The guide (`docs-app/`) documents every public argument, control and hook, each with a live,
tested example. A change to the public API updates its guide page and example in the same PR.
See "The guide" in CONTRIBUTING.md.

## Plans and decisions

The plan is a skillsaw PRD page: `docs/prd/2026-10-14-formwright-plan/index.html`. The HTML is
the source. `docs/index.html` is the knowledge base of the skillsaw pages, on the site at
https://ember-workbench.dev/formwright/docs/index.html. Do not write a new plan or ADR in
Markdown.

- A new plan: `npx @skillsaw/cli prd new <slug> --title "<Title>" --owner "<Owner>"`. A new
  decision: `npx @skillsaw/cli adr new <slug> --title "<Decision>" --owner "<Deciders>" --prd docs/prd/<dir>`.
- After you edit a page: `npx @skillsaw/cli prd build <file>` (or `adr build`), then
  `npx @skillsaw/cli tree build`. Do not edit `docs/prd/index.html`, `docs/index.html` or
  `docs/*/_assets/`: the CLI writes them.
- `docs/tree.json` places the pages in the knowledge base. Its `up` link goes to the Ember
  Workbench knowledge base.
- The plan came from `FORMWRIGHT_PLAN.md` and keeps its text. A section that the Markdown file
  did not have says "Not recorded in the original plan", so `prd check` reports those sections.

## Prose

Write the site and the guide at about 80% strictness to ASD-STE100 Simplified Technical English:

- Use the active voice. Use the imperative for instructions.
- Use simple, common words: "use", not "utilize"; "show", not "display".
- Keep each sentence under 20 words. Put one action in each sentence.
- Remove fluff, filler adjectives, jokes and ambiguity. Write "do not", not "don't".

Code, commands, identifiers, quoted text and the UI copy of examples stay as they are.
