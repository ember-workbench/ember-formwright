# frozen_string_literal: true

require "openssl"

module Formwright
  # The key of a request, its scope and the store key (FR-1 and FR-2 of the protocol page).
  module Idempotency
    # The name of the request header.
    IDEMPOTENCY_HEADER = "Idempotency-Key"

    # The published format of a key: 16 to 255 characters from A-Z, a-z, 0-9, ".", "_", ":"
    # and "-". A UUID matches it.
    KEY_PATTERN = /\A[A-Za-z0-9._:-]{16,255}\z/

    QUOTED = /\A"([^"\\]*)"\z/n
    private_constant :QUOTED

    # The result of {Idempotency.parse_key}: +result+ is +:valid+ (with the +key+), +:missing+
    # or +:invalid+.
    KeyResult = Data.define(:result, :key) do
      def valid? = result == :valid
      def missing? = result == :missing
      def invalid? = result == :invalid
    end

    MISSING = KeyResult.new(result: :missing, key: nil)
    INVALID = KeyResult.new(result: :invalid, key: nil)
    private_constant :MISSING, :INVALID

    module_function

    # Reads the value of the Idempotency-Key header. The value is a Structured Field string
    # ("8e03978e-...") or, as Stripe clients send it, a bare token. The vectors in
    # protocol/vectors/keys.json define each case.
    #
    # @param header [String, nil] the field value after the server joins repeated lines, or nil
    # @return [KeyResult]
    def parse_key(header)
      return MISSING if header.nil?

      value = header.to_s.b.sub(/\A[ \t]+/n, "").sub(/[ \t]+\z/n, "")
      return MISSING if value.empty?

      candidate = QUOTED.match(value)&.[](1) || value
      return INVALID unless KEY_PATTERN.match?(candidate)

      KeyResult.new(result: :valid, key: candidate.dup.force_encoding(Encoding::UTF_8).freeze)
    end

    # The hex SHA-256 of a string (as bytes).
    #
    # @param input [String]
    # @return [String] 64 lower-case hex characters
    def sha256_hex(input)
      OpenSSL::Digest::SHA256.hexdigest(input)
    end

    # The default scope of a request: "user:<id>" for a signed-in user, else
    # "authorization:<SHA-256 of the Authorization header>", else "anonymous". An empty value
    # counts as no value.
    #
    # @param user [#to_s, nil] the id of the user that the framework knows
    # @param authorization [String, nil] the value of the Authorization header
    # @return [String]
    def default_scope(user, authorization = nil)
      user = user.to_s
      return "user:#{user}" unless user.empty?

      authorization = authorization.to_s
      return "authorization:#{sha256_hex(authorization)}" unless authorization.empty?

      "anonymous"
    end

    # The key of a record in the store: the hex SHA-256 of the scope, the method, the path and
    # the key, with a line feed between each part. A store dump shows no client key.
    #
    # @param scope [String] the scope of the request ({default_scope})
    # @param request_method [String] the request method; it is put in upper case
    # @param path [String] the request path as received, with no query string
    # @param key [String] the parsed idempotency key
    # @return [String] 64 lower-case hex characters
    def store_key(scope, request_method, path, key)
      sha256_hex([scope, request_method.to_s.upcase, path, key].map { |part| part.to_s.b }.join("\n".b))
    end
  end
end
