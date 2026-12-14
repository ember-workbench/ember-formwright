import compatModules from '@embroider/virtual/compat-modules'
import { startJig } from '@jig-ts/ember'
import { setupJoineryForms } from '@ember-joinery/formwright'
import App from 'test-app/app'
import config from 'test-app/config/environment'
// Only the stories page gets Joinery. The app and its tests keep Formwright's theme and layout.
import '@ember-joinery/ember/tokens.css'
import '@ember-joinery/ember/joinery.css'

setupJoineryForms()

void startJig({
  App,
  config,
  modules: compatModules,
  title: 'Formwright',
  stories: import.meta.glob('../app/stories/**/*.story.gts', { eager: true }),
  docs: import.meta.glob('../app/stories/**/*.docs.md', { eager: true }),
  start: 'Formwright/Introduction',
})
