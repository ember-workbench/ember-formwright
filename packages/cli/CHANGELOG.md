# ember-formwright

## 4.5.0

### Minor Changes

- 621b395: The new `ember-formwright` CLI copies the source of the Formwright components into your Ember
  app, as the `add` command of shadcn/ui does: `npx ember-formwright add form`. `list` shows the
  components. `add` again updates a copy that you did not change, and `--dry-run`, `--diff` and
  `--view` show the changes first.
