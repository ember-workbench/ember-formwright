# frozen_string_literal: true

require "rack"
require "stringio"
require_relative "middleware/prefixed_input"
require_relative "middleware/recording_body"

module Formwright
  module Idempotency
    # A Rack middleware that runs each POST and PATCH with an Idempotency-Key one time, and
    # replays the saved response for a retry. It works in each Rack app: Rails, Sinatra, Hanami,
    # Roda or a plain Rack app.
    #
    #   use Formwright::Idempotency::Middleware,
    #       store: Formwright::Idempotency::RedisStore.new(Redis.new),
    #       required: ["/payments"]
    #
    # The middleware reads the raw request body to make the fingerprint, then gives the handler
    # the same bytes in +rack.input+. Put it after the middleware that sets the user, for
    # example Warden, so that the default scope finds the user.
    class Middleware
      # The env key of the engine, for {Controller}.
      ENGINE = "formwright.idempotency.engine"
      # The env key of the reason why a request has no protection: +:method+, +:missing_key+ or
      # +:too_large+.
      PASS_REASON = "formwright.idempotency.pass"

      # The default principal: the id of the Warden user, as Devise sets it.
      WARDEN_USER = lambda do |request|
        user = request.env["warden"]&.user
        user.respond_to?(:id) ? user.id : user
      end

      RACK_INPUT = "rack.input"
      MULTIPLE_VALUES = defined?(::Rack::Headers) ? :array : :lines
      # What the middleware keeps of one handler response while it saves the record.
      Reply = Data.define(:ticket, :status, :headers, :pairs) do
        def rack(body)
          [status, headers, body]
        end
      end
      private_constant :RACK_INPUT, :MULTIPLE_VALUES, :Reply

      # @return [Engine]
      attr_reader :engine

      # @param app [#call] the next Rack app
      # @param store [#claim, #complete, #release] the place that keeps the records (required)
      # @param scope [#call, nil] gets the Rack::Request and gives the principal, for example the
      #   id of the user. With no value, the scope is a hash of the Authorization header, else
      #   anonymous. The default is {WARDEN_USER}.
      # @param logger [Logger, nil] gets a debug line for each event; with no logger and no
      #   on_event, the middleware warns on standard error for too-large and anonymous-scope only
      # @param on_event [#call, nil] gets each {Event}, in place of the default
      # @param options [Hash] the options of {Engine#initialize}: methods, required, ttl,
      #   lock_timeout, save_server_errors, max_body_bytes, max_response_bytes and save_headers
      def initialize(app, store:, scope: nil, logger: nil, on_event: nil, **options)
        @app = app
        @scope = scope || WARDEN_USER
        @engine = Engine.new(store: store, on_event: on_event || (logger ? Events.logger(logger) : Events::WARN),
                             **options)
      end

      # @param env [Hash] the Rack env
      # @return [Array] the Rack response
      def call(env)
        # A second middleware in the same stack would claim the record again and answer 409.
        other = env[ENGINE]
        return @app.call(env) if other && !other.equal?(@engine)

        env[ENGINE] = @engine
        dispatch(env, @engine.begin(**begin_arguments(env)))
      end

      # A Rack response from a saved response or a problem.
      #
      # @param saved [SavedResponse]
      # @return [Array] status, headers and body
      def self.to_rack(saved)
        headers = {}
        saved.headers.each do |name, value|
          existing = headers[name]
          headers[name] =
            if existing.nil? then value
            elsif MULTIPLE_VALUES == :array then [*existing, value]
            else "#{existing}\n#{value}"
            end
        end
        no_body = saved.body.empty? || ::Rack::Utils::STATUS_WITH_NO_ENTITY_BODY.key?(saved.status)
        [saved.status, headers, no_body ? [] : [saved.body]]
      end

      private

      # The arguments of {Engine#begin} for a request.
      def begin_arguments(env)
        path = "#{env['SCRIPT_NAME']}#{env['PATH_INFO']}"
        query = env["QUERY_STRING"].to_s
        {
          request_method: env["REQUEST_METHOD"], path: path, target: query.empty? ? path : "#{path}?#{query}",
          key: env["HTTP_IDEMPOTENCY_KEY"], content_type: env["CONTENT_TYPE"],
          content_length: content_length(env["CONTENT_LENGTH"]),
          scope: -> { Idempotency.default_scope(@scope.call(::Rack::Request.new(env)), env["HTTP_AUTHORIZATION"]) },
          body: -> { read_body(env) }
        }
      end

      def dispatch(env, result)
        case result.action
        when :pass
          env[PASS_REASON] = result.reason
          @app.call(env)
        when :respond then Middleware.to_rack(result.response)
        else proceed(env, result.ticket)
        end
      end

      # Each exception releases the record, also one that is not a StandardError (for example a
      # request timeout), then goes on to the server.
      def proceed(env, ticket)
        status, headers, body = @app.call(env)
      rescue Exception # rubocop:disable Lint/RescueException -- the comment above gives the reason
        @engine.abort(ticket)
        raise
      else
        keep(ticket, status.to_i, headers, body)
      end

      # Saves the response, then returns it. The record is complete before the server writes the
      # response, so a retry right after it gets the replay.
      def keep(ticket, status, headers, body)
        reply = Reply.new(ticket: ticket, status: status, headers: headers, pairs: header_pairs(headers))
        limit = @engine.max_response_bytes
        if body.respond_to?(:to_ary) then keep_array(reply, body, limit)
        elsif file_body?(body) then keep_file(reply, body, limit)
        elsif unsaved_body?(reply, body, limit) then keep_empty(reply, body)
        else keep_stream(reply, body, limit)
        end
      end

      def keep_array(reply, body, limit)
        chunks = body.to_ary
        finish(reply, join(chunks, limit))
        reply.rack(::Rack::BodyProxy.new(chunks) { close_body(body) })
      end

      def close_body(body)
        body.close if body.respond_to?(:close)
      end

      def file_body?(body)
        body.respond_to?(:to_path) && File.file?(body.to_path)
      end

      def keep_file(reply, body, limit)
        size = File.size(body.to_path)
        finish(reply, size <= limit ? File.binread(body.to_path) : "".b)
        reply.rack(body)
      end

      # A streaming body, or a body over the limit: the record keeps an empty body.
      def unsaved_body?(reply, body, limit)
        length = content_length(reply.pairs.find { |name, _| name.casecmp?("content-length") }&.last)
        (length && length > limit) || !body.respond_to?(:each)
      end

      def keep_empty(reply, body)
        finish(reply, "".b)
        reply.rack(body)
      end

      def keep_stream(reply, body, limit)
        recording = RecordingBody.new(body, limit) do |bytes|
          bytes ? finish(reply, bytes) : @engine.abort(reply.ticket)
        end
        reply.rack(recording)
      end

      def finish(reply, bytes)
        @engine.finish(reply.ticket, SavedResponse.new(status: reply.status, headers: reply.pairs, body: bytes))
      end

      def header_pairs(headers)
        headers.each_with_object([]) do |(name, value), out|
          values = value.is_a?(Array) ? value : value.to_s.split("\n", -1)
          values.each { |one| out << [name.to_s, one.to_s] }
        end
      end

      def content_length(value)
        Integer(value, 10) if value.to_s.match?(/\A\d+\z/)
      end

      # Reads the body up to one byte over the limit, then gives the app the full body again.
      def read_body(env)
        input = env[RACK_INPUT]
        return "".b if input.nil?

        bytes = input.read(@engine.max_body_bytes + 1) || "".b
        # read(length) of an IO gives a binary string. Another input can give another encoding,
        # and the handler must get binary bytes.
        bytes = bytes.b unless bytes.encoding == Encoding::BINARY
        restore_input(env, input, bytes)
        bytes
      end

      def restore_input(env, input, bytes)
        if bytes.bytesize <= @engine.max_body_bytes then env[RACK_INPUT] = StringIO.new(bytes)
        elsif input.respond_to?(:rewind) then input.rewind
        else env[RACK_INPUT] = PrefixedInput.new(bytes, input)
        end
      end

      def join(chunks, limit)
        return "".b if chunks.sum(&:bytesize) > limit

        chunks.each_with_object(String.new(encoding: Encoding::BINARY)) { |chunk, out| out << chunk.b }
      end
    end
  end
end
