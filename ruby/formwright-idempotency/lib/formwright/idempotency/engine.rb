# frozen_string_literal: true

module Formwright
  module Idempotency
    # A claimed request. Give it to {Engine#finish} or {Engine#abort}. +started+ is the
    # monotonic time of the start, in milliseconds.
    Ticket = Data.define(:store_key, :token, :request_method, :path, :started)

    # The result of {Engine#begin}.
    #
    # - +:pass+: run the handler with no protection. +reason+ is +:method+, +:missing_key+ or
    #   +:too_large+.
    # - +:respond+: write +response+, and do not run the handler: a replay or a problem.
    # - +:proceed+: run the handler, then call {Engine#finish} with its response, or
    #   {Engine#abort} on an exception. +ticket+ is set.
    Begin = Data.define(:action, :response, :ticket, :reason) do
      def self.pass(reason)
        new(action: :pass, response: nil, ticket: nil, reason: reason)
      end

      def self.respond(response)
        new(action: :respond, response: response, ticket: nil, reason: nil)
      end

      def self.proceed(ticket)
        new(action: :proceed, response: nil, ticket: ticket, reason: nil)
      end
    end

    # The protocol in one class, with no framework. A middleware calls {#begin} before the
    # handler, then {#finish} or {#abort}. The engine is thread-safe when its store is.
    class Engine
      # One request in the engine: the upper-case method, the path and the start time.
      Call = Data.define(:verb, :path, :started)
      private_constant :Call

      attr_reader :store, :ttl, :lock_timeout, :max_body_bytes, :max_response_bytes

      # @param store [#claim, #complete, #release] the place that keeps the records (required)
      # @param methods [Array<String>] the methods to protect
      # @param required [Boolean, Array<String>, #call] refuse a request with no key: true for
      #   each route, a list of paths, or a callable that gets the path and the method
      # @param ttl [Numeric] how long a completed record stays, in seconds
      # @param lock_timeout [Numeric] how long an in-flight record stays, in seconds
      # @param save_server_errors [Boolean] save a 5xx response too
      # @param max_body_bytes [Integer] a bigger request body passes with no protection
      # @param max_response_bytes [Integer] a bigger response is replayed with an empty body
      # @param save_headers [Array<String>] more response headers to keep
      # @param on_event [#call, nil] gets each {Event}; the default is {Events::WARN}
      # skillsaw-exempt CQ-PARAM: Public API. A change of the parameters breaks the callers.
      def initialize(store:, methods: DEFAULTS[:methods], required: false, ttl: DEFAULTS[:ttl],
                     lock_timeout: DEFAULTS[:lock_timeout], save_server_errors: false,
                     max_body_bytes: DEFAULTS[:max_body_bytes], max_response_bytes: DEFAULTS[:max_response_bytes],
                     save_headers: [], on_event: nil)
        raise ArgumentError, "Formwright::Idempotency needs a store" if store.nil?

        @store = store
        @methods = methods.map { |name| name.to_s.upcase }.to_set.freeze
        @required = required_check(required)
        @ttl = ttl.to_f
        @lock_timeout = lock_timeout.to_f
        @save_server_errors = save_server_errors ? true : false
        @max_body_bytes = Integer(max_body_bytes)
        @max_response_bytes = Integer(max_response_bytes)
        @save_headers = save_headers.map(&:to_s).freeze
        @on_event = on_event || Events::WARN
        @anonymous_reported = false
        @anonymous_lock = Mutex.new
      end

      # Decides what happens to a request before the handler.
      #
      # @param request_method [String] the request method
      # @param path [String] the path as received, with no query string
      # @param target [String] the path and the query string as received
      # @param key [String, nil] the value of the Idempotency-Key header
      # @param scope [#call] gives the scope string; called only for a protected request
      # @param body [#call] gives the body bytes; called only for a protected request, one time
      # @param content_type [String, nil] the value of the Content-Type header
      # @param content_length [Integer, nil] the value of the Content-Length header, if known
      # @return [Begin]
      # skillsaw-exempt CQ-PARAM: Public API. A change of the parameters breaks the callers.
      def begin(request_method:, path:, target:, key:, scope:, body:, content_type: nil, content_length: nil)
        call = Call.new(verb: request_method.to_s.upcase, path: path, started: Engine.now)
        return Begin.pass(:method) unless @methods.include?(call.verb)

        parsed = Idempotency.parse_key(key)
        early = key_problem(parsed, call) || length_pass(content_length, call)
        return early if early

        bytes = body.call
        return too_large(call) if bytes.bytesize > @max_body_bytes

        store_key = store_key_of(call, scope.call, parsed.key)
        print = Idempotency.fingerprint(request_method: call.verb, target: target, content_type: content_type,
                                        body: bytes)
        claim_record(call, store_key, print)
      end

      # Saves or releases the record after the handler, by the status of its response.
      #
      # @param ticket [Ticket] the ticket from {#begin}
      # @param response [SavedResponse] the status, each header and the full body of the handler
      #   response; a middleware that cannot keep the body gives an empty body
      def finish(ticket, response)
        return abort(ticket) if Idempotency.save_decision(response.status, @save_server_errors) == :release

        body = response.body.to_s
        body = Idempotency.fits_response_limit?(body.bytesize, @max_response_bytes) ? body.b : "".b
        headers = Idempotency.saved_headers(response.headers, @save_headers)
        @store.complete(ticket.store_key, ticket.token,
                        SavedResponse.new(status: response.status, headers: headers, body: body), @ttl)
        emit("saved", ticket_call(ticket), ticket.store_key)
        nil
      end

      # Releases the record after an exception in the handler, so that a retry runs it again.
      #
      # @param ticket [Ticket] the ticket from {#begin}
      def abort(ticket)
        @store.release(ticket.store_key, ticket.token)
        emit("released", ticket_call(ticket), ticket.store_key)
        nil
      end

      # A saved response with the replay header.
      #
      # @param saved [SavedResponse] the response from the store
      # @return [SavedResponse]
      def replay(saved)
        saved.with(headers: [*saved.headers, [REPLAYED_HEADER[0].downcase, REPLAYED_HEADER[1]]])
      end

      # The missing-key problem for a request that the {#begin} let pass with the reason
      # +:missing_key+, when a controller requires a key ({Controller}). It reports missing-key.
      #
      # @param request_method [String]
      # @param path [String]
      # @return [SavedResponse]
      def refuse_missing_key(request_method:, path:)
        problem("missing-key", Call.new(verb: request_method.to_s.upcase, path: path, started: Engine.now)).response
      end

      # @return [Float] the monotonic time in milliseconds
      def self.now
        Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond)
      end

      private

      def key_problem(parsed, call)
        return problem("invalid-key", call) if parsed.invalid?
        return unless parsed.missing?
        return Begin.pass(:missing_key) unless @required.call(call.path, call.verb)

        problem("missing-key", call)
      end

      def length_pass(content_length, call)
        too_large(call) if content_length && content_length > @max_body_bytes
      end

      def required_check(required)
        case required
        when true, false, nil then ->(_path, _method) { required ? true : false }
        when Array then ->(path, _method) { required.include?(path) }
        else
          raise ArgumentError, "required is true, false, a list of paths or a callable" unless required.respond_to?(:call)

          ->(path, method) { required.call(path, method) ? true : false }
        end
      end

      def store_key_of(call, scope_value, key)
        store_key = Idempotency.store_key(scope_value, call.verb, call.path, key)
        report_anonymous(call, store_key) if scope_value == "anonymous"
        store_key
      end

      def claim_record(call, store_key, print)
        claim = @store.claim(store_key, print, @lock_timeout)
        case
        when claim.claimed? then start(call, store_key, claim.token)
        when claim.fingerprint != print then problem("key-reused", call, store_key)
        when claim.in_flight? then problem("in-progress", call, store_key)
        else
          emit("replayed", call, store_key)
          Begin.respond(replay(claim.response))
        end
      end

      def start(call, store_key, token)
        emit("claimed", call, store_key)
        Begin.proceed(Ticket.new(store_key: store_key, token: token, request_method: call.verb,
                                 path: call.path, started: call.started))
      end

      def ticket_call(ticket)
        Call.new(verb: ticket.request_method, path: ticket.path, started: ticket.started)
      end

      def problem(name, call, store_key = nil)
        emit(name, call, store_key)
        Begin.respond(Idempotency.problem_response(name))
      end

      def too_large(call)
        emit("too-large", call, nil)
        Begin.pass(:too_large)
      end

      def report_anonymous(call, store_key)
        emit("anonymous-scope", call, store_key) if first_anonymous?(call)
      end

      def first_anonymous?(call)
        return false if @anonymous_reported || !@required.call(call.path, call.verb)

        @anonymous_lock.synchronize { @anonymous_reported ? false : (@anonymous_reported = true) }
      end

      def emit(type, call, store_key)
        @on_event.call(Event.new(type: type, request_method: call.verb, path: call.path, store_key: store_key,
                                 duration: Engine.now - call.started))
      end
    end
  end
end
