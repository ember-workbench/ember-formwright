import js from '@eslint/js'
import tseslint from 'typescript-eslint'
import ember from 'eslint-plugin-ember/recommended'
import prettier from 'eslint-config-prettier'
import globals from 'globals'

export default tseslint.config(
  {
    ignores: [
      '**/dist/**',
      '**/dist-jig/**',
      '**/declarations/**',
      '**/*.d.ts',
      '.claude/**',
      'docs/**',
      // The packages of other languages: they have no JavaScript of their own, but their
      // dependency folders (a Python virtual environment, for example) do.
      'python/**',
      'php/**',
      'java/**',
      'go/**',
      'ruby/**',
      'dotnet/**',
      // The site assembled for a local preview (CONTRIBUTING.md, The website).
      '_site/**',
      'examples/**',
      'test-app/config/**',
      'docs-app/config/**',
      '**/*.cjs',
      // The shared Ember Workbench footer: copies of the kit, written by its script.
      'scripts/workbench-footer/**',
      // The Ember Workbench "Works on" kit: a copy, checked by scripts/workbench-works-on.test.mjs.
      'scripts/workbench-works-on/**',
      'scripts/release-kit/**',
      'docs-app/app/components/workbench-footer.gts',
      'docs-app/app/components/workbench-header.gts',
    ],
  },
  js.configs.recommended,
  ...tseslint.configs.recommended,
  ember.configs.base,
  ember.configs.gts,
  {
    files: ['**/*.{ts,gts}'],
    languageOptions: { parser: ember.parser, globals: globals.browser },
    rules: {
      '@typescript-eslint/consistent-type-imports': 'error',
      '@typescript-eslint/no-explicit-any': 'off',
      '@typescript-eslint/no-unused-vars': [
        'error',
        { argsIgnorePattern: '^_', varsIgnorePattern: '^_' },
      ],
    },
  },
  {
    files: ['packages/*/src/**/*.{ts,gts}'],
    rules: {
      'no-restricted-syntax': [
        'error',
        {
          selector: "BinaryExpression > UnaryExpression[operator='typeof']",
          message: 'Check types with @sindresorhus/is (isString, isFunction, …), not typeof.',
        },
      ],
    },
  },
  {
    files: ['**/*.mjs', 'eslint.config.js', 'scripts/**'],
    languageOptions: { globals: globals.node },
  },
  prettier,
)
