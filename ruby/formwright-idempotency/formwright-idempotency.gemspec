# frozen_string_literal: true

require_relative "lib/formwright/idempotency/version"

Gem::Specification.new do |spec|
  spec.name = "formwright-idempotency"
  spec.version = Formwright::Idempotency::VERSION
  spec.authors = ["Joe Gaudet"]
  spec.email = ["joe@joegaudet.com"]

  spec.summary = "Idempotent POST and PATCH for Rack and Rails, with the Idempotency-Key header."
  spec.description = "A Rack middleware and a Rails Railtie that run each POST and PATCH with an " \
                     "Idempotency-Key one time, and replay the saved response for a retry. It follows " \
                     "draft-ietf-httpapi-idempotency-key-header-09 and the Formwright Idempotency Protocol. " \
                     "Stores: memory, Redis and ActiveRecord."
  spec.homepage = "https://ember-workbench.dev/formwright/"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.2"

  spec.metadata["source_code_uri"] =
    "https://github.com/ember-workbench/ember-formwright/tree/main/ruby/formwright-idempotency"
  spec.metadata["bug_tracker_uri"] = "https://github.com/ember-workbench/ember-formwright/issues"
  spec.metadata["rubygems_mfa_required"] = "true"

  spec.files = Dir["lib/**/*.{rb,tt}", "LICENSE.md", "README.md"]
  spec.require_paths = ["lib"]

  # Rails, ActiveRecord and the redis gem are optional: the app that uses the Railtie or a store
  # has them.
  spec.add_dependency "rack", ">= 2.2", "< 4"
end
