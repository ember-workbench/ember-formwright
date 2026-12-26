# Copy the source

Use the components from npm, or copy their source into your app and own it. The
`ember-formwright` CLI copies a component, as the `add` command of shadcn/ui does.

**Not on npm yet.** The `ember-formwright` package comes with the next release of Formwright. Until then, `npx` cannot
find it.

```bash
npx ember-formwright add form
```

The CLI writes the Form into `app/formwright/`. It also writes the components that the Form
uses, the controls, and each file that they import. A relative import in a copy finds the other
copies. Then the CLI installs the npm packages that the copies import, with the package manager
of your lockfile.

`npx ember-formwright list` shows the names. `--all` copies all the components.

## What you get

- **The source of this version.** Each release of Formwright publishes a release of the CLI
  with the same version. The CLI has the source of that release.
- **`formwright.json`.** The first `add` writes it: the folder of the copies, and a hash of each
  file that it wrote. Commit it with the copies.
- **TypeScript.** The copies are `.gts` and `.ts` files. Your app needs TypeScript and
  `@babel/plugin-transform-typescript`.
- **The same CSS classes.** The copies use the classes of `@ember-formwright/ember/theme.css`.
  Import it, or copy it into your styles. See [Theming](../going-further/theming.md).
- **The same test selectors.** The harnesses of `@ember-formwright/test-support` find your
  copies. See [Testing](../going-further/testing.md).

<div class="callout">

A copy of an add-on control, such as `power-select`, imports `@ember-formwright/ember` from npm.
To use it with your copy of the Form, change that import to your copy.

</div>

## Update a copy

Run `add` again with the new version. The CLI updates each copy that you did not change. It
does not overwrite a copy that you changed: it asks, or it keeps your file and tells you.

```bash
npx ember-formwright@latest add form --dry-run          # the files that change
npx ember-formwright@latest add form --diff form.gts    # the change to one file
npx ember-formwright@latest add form --overwrite        # use the new version
```

| Option          | What it does                                                       |
| --------------- | ------------------------------------------------------------------ |
| `--path <path>` | The folder of the copies. The default is `app/formwright`.         |
| `--cwd <cwd>`   | The folder of your app. The default is the current folder.         |
| `--yes`         | Do not ask. Files that you changed stay as they are.               |
| `--overwrite`   | Overwrite the files that exist.                                    |
| `--dry-run`     | Show the changes, and write nothing.                               |
| `--diff [file]` | Show the diffs: the first five changed files, or the named file.   |
| `--view [file]` | Show the files of this version: the first five, or the named file. |
