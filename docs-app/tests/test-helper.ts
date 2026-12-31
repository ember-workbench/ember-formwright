import '@harnessed-ts/should/register'
import Application from 'docs-app/app'
import config from 'docs-app/config/environment'
import * as QUnit from 'qunit'
import { setApplication } from '@ember/test-helpers'
import { setup } from 'qunit-dom'
import { install } from '@harnessed-ts/qunit'
import { configure } from '@harnessed-ts/core'
import { start as qunitStart, setupEmberOnerrorValidation } from 'ember-qunit'

// `testId('x')` finds `data-test-x`, as in the Scribe harnesses (the guide palette test).
configure({ testIdAttribute: 'data-test-*' })
// `install` counts each passed `.should` check as a QUnit assertion, so QUnit fails a test with
// no check.
install(QUnit)

export function start() {
  setApplication(Application.create(config.APP))
  setup(QUnit.assert)
  setupEmberOnerrorValidation()
  qunitStart()
}
