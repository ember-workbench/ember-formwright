import '@harnessed-ts/should/register'
import Application from 'ember-classic/app'
import config from 'ember-classic/config/environment'
import * as QUnit from 'qunit'
import { setApplication } from '@ember/test-helpers'
import { setup } from 'qunit-dom'
import { install } from '@harnessed-ts/qunit'
import { loadTests } from 'ember-qunit/test-loader'
import { start, setupEmberOnerrorValidation } from 'ember-qunit'

// `install` counts each passed `.should` check as a QUnit assertion, so QUnit fails a test with
// no check.
install(QUnit)

setApplication(Application.create(config.APP))

setup(QUnit.assert)
setupEmberOnerrorValidation()
loadTests()
start()
