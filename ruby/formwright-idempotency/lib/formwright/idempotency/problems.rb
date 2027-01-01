# frozen_string_literal: true

require "json"

module Formwright
  # The problems that the middleware answers (FR-7 of the protocol page).
  module Idempotency
    # The base of each problem type: the guide page.
    PROBLEM_TYPE_BASE = "https://ember-workbench.dev/formwright/guide/going-further/idempotency.md"

    problem = lambda do |name, status, title, detail|
      { "type" => "#{PROBLEM_TYPE_BASE}##{name}", "title" => title, "status" => status, "detail" => detail }.freeze
    end

    # The four RFC 9457 problems, by name. The title and the detail of missing-key, in-progress
    # and key-reused are the text of draft-ietf-httpapi-idempotency-key-header-09, section 2.7.
    PROBLEMS = {
      "missing-key" => problem.call(
        "missing-key", 400, "Idempotency-Key is missing",
        "This operation is idempotent and it requires correct usage of Idempotency Key."
      ),
      "invalid-key" => problem.call(
        "invalid-key", 400, "Idempotency-Key is not valid",
        'An Idempotency-Key is a string of 16 to 255 characters from A-Z, a-z, 0-9, ".", "_", ":" and "-".'
      ),
      "in-progress" => problem.call(
        "in-progress", 409, "A request is outstanding for this Idempotency-Key",
        "A request with the same Idempotency-Key for the same operation is being processed or is outstanding."
      ),
      "key-reused" => problem.call(
        "key-reused", 422, "Idempotency-Key is already used",
        "This operation is idempotent and it requires correct usage of Idempotency Key. " \
        "Idempotency Key must not be reused across different payloads of this operation."
      )
    }.freeze

    PROBLEM_RESPONSES = PROBLEMS.to_h do |name, details|
      headers = [%w[content-type application/problem+json], %w[content-language en]]
      headers << %w[retry-after 1] if name == "in-progress"
      response = SavedResponse.new(status: details.fetch("status"), headers: headers.freeze,
                                   body: JSON.generate(details).b.freeze)
      [name, response]
    end.freeze
    private_constant :PROBLEM_RESPONSES

    module_function

    # The response of a problem: its status, application/problem+json, Content-Language: en,
    # Retry-After: 1 for in-progress, and the JSON body.
    #
    # @param name [String, Symbol] "missing-key", "invalid-key", "in-progress" or "key-reused"
    # @return [SavedResponse]
    def problem_response(name)
      PROBLEM_RESPONSES.fetch(name.to_s)
    end
  end
end
