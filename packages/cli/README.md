# ember-formwright

Copy the components of [Formwright](https://ember-workbench.dev/formwright/) into your Ember
app, and update them: the `add` command of shadcn/ui, for Ember.

```bash
npx ember-formwright add form
```

This command writes the source of the Form into `app/formwright/`. It also writes the
components that the Form uses (Field, Errors, the built-in controls) and the files that they
import. Then it installs the npm packages that the copies import, for example
`@switchyard-ts/core`. You own the copies. Change them as necessary.

The copies are TypeScript (`.gts`). Your app needs TypeScript and
`@babel/plugin-transform-typescript`. The copies use the CSS classes of Formwright: import
`@ember-formwright/ember/theme.css`.

A copy of an add-on control (`power-select`, `power-calendar`, `maskito`, `phone`, `tiptap`,
`file-upload`, `layouts`, `schema-form`, `schema-fields`) imports `@ember-formwright/ember` from
npm. To use it with your copy of the Form, change that import to your copy.

## Commands

```bash
ember-formwright add [components...] [options]
ember-formwright list
```

| Option          | Short | What it does                                                                           |
| --------------- | ----- | -------------------------------------------------------------------------------------- |
| `--yes`         | `-y`  | Do not ask. Files that you changed stay as they are.                                   |
| `--overwrite`   | `-o`  | Overwrite the files that exist                                                         |
| `--cwd <cwd>`   | `-c`  | The folder of your app (default: the current folder)                                   |
| `--all`         | `-a`  | Add all the components                                                                 |
| `--path <path>` | `-p`  | The folder of the copies (default: the path in `formwright.json`, or `app/formwright`) |
| `--silent`      | `-s`  | Show no output                                                                         |
| `--dry-run`     |       | Show the changes, and write nothing                                                    |
| `--diff [path]` |       | Show the diffs: the first five changed files, or the named file. Writes nothing        |
| `--view [path]` |       | Show the files of this version: the first five, or the named file. Writes nothing      |

The first `add` writes `formwright.json`: the path of the copies, and a hash of each file that it
wrote. Later commands read it. Commit it with the copies.

`ember-formwright --version` shows the version. `--help` shows the usage.

## Update the copies

Run `add` again with the version that you want. A copy that you did not change gets the new
version. The CLI never overwrites a copy that you changed without a question:

```bash
npx ember-formwright@latest add form --dry-run          # the files that change
npx ember-formwright@latest add form --diff form.gts    # the change to one file
npx ember-formwright@latest add form --overwrite        # use the new version
```

The guide page [Copy the source](https://ember-workbench.dev/formwright/guide/getting-started/copy.md)
has the details.
