# frozen_string_literal: true

module Formwright
  # What a record keeps of a response, and when (FR-5 and FR-6 of the protocol page).
  module Idempotency
    # The defaults of the options. Each time is in seconds.
    DEFAULTS = {
      # The methods that the middleware protects.
      methods: %w[POST PATCH].freeze,
      # How long a completed record stays: 24 hours.
      ttl: 86_400,
      # How long an in-flight record stays: 60 seconds.
      lock_timeout: 60,
      # A bigger request body passes with no protection: 10 MiB.
      max_body_bytes: 10_485_760,
      # A bigger response is replayed with an empty body: 1 MiB.
      max_response_bytes: 1_048_576
    }.freeze

    # The response headers that a record keeps. The save_headers option adds more.
    SAVED_HEADERS = %w[content-type content-language location etag last-modified cache-control link].freeze

    # The response headers that a record never keeps, also when save_headers names them.
    NEVER_SAVED_HEADERS = %w[set-cookie content-length transfer-encoding].freeze

    # The header that marks a replay.
    REPLAYED_HEADER = %w[Idempotent-Replayed true].freeze

    module_function

    # What the middleware does with a record after the handler. A 5xx, a 408, a 425 and a 429
    # release the record, so that a retry runs the handler again. Each other status is saved.
    #
    # @param status [Integer] the status of the handler response
    # @param save_server_errors [Boolean] save a 5xx too, as Stripe does
    # @return [Symbol] +:save+ or +:release+
    def save_decision(status, save_server_errors = false)
      return :release if [408, 425, 429].include?(status)
      return :release if status >= 500 && !save_server_errors

      :save
    end

    # The headers that a record keeps, from the headers of a response.
    #
    # @param headers [Enumerable<Array(String, String)>] the name and the value of each header
    # @param save_headers [Array<String>] more names to keep, in any case
    # @return [Array<Array(String, String)>] the kept headers, with lower-case names, in the
    #   order of the response
    def saved_headers(headers, save_headers = [])
      keep = Set.new(SAVED_HEADERS) | save_headers.map { |name| name.to_s.downcase }
      keep.subtract(NEVER_SAVED_HEADERS)
      headers.each_with_object([]) do |(name, value), out|
        lower = name.to_s.downcase
        out << [lower, value] if keep.include?(lower)
      end
    end

    # Whether a record keeps the body of a response.
    #
    # @param bytes [Integer] the size of the body
    # @param max_response_bytes [Integer] the limit
    # @return [Boolean] true when the body is at the limit or under it
    def fits_response_limit?(bytes, max_response_bytes)
      bytes <= max_response_bytes
    end
  end
end
