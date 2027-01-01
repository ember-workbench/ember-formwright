# frozen_string_literal: true

require "digest"
require "json"
require "rack"
require "securerandom"
require "formwright/idempotency"

# The parts that the Rails app and the Rack app share: the options of each profile, the store,
# the counts and the answer of the handler. The contract is FR-10 of the Idempotency Protocol
# page; packages/idempotency-conformance/src/app.ts is the reference app.
module Conformance
  # The options of each profile. Each time is in seconds.
  PROFILES = {
    "default" => { required: ["/required"] },
    "custom" => {
      methods: %w[POST PATCH PUT], required: true, ttl: 2, lock_timeout: 2, save_server_errors: true,
      max_body_bytes: 2048, max_response_bytes: 1024, save_headers: ["X-Saved"]
    }
  }.freeze

  # The scope hook of each conformance app: the X-User header is the user.
  USER = ->(request) { request.get_header("HTTP_X_USER") }

  module_function

  # @return [Hash] the options of the profile in FW_IDEM_PROFILE
  def profile
    name = ENV.fetch("FW_IDEM_PROFILE", "")
    name = "default" if name.empty?
    PROFILES.fetch(name) { raise ArgumentError, "FW_IDEM_PROFILE must be default or custom, not #{name}" }
  end

  # The store of FW_IDEM_STORE: memory (the default), redis or sql.
  def store
    case ENV.fetch("FW_IDEM_STORE", "memory")
    when "memory" then Formwright::Idempotency::MemoryStore.new
    when "redis" then redis_store
    when "sql" then Formwright::Idempotency::ActiveRecordStore.new
    else raise ArgumentError, "FW_IDEM_STORE must be memory, redis or sql"
    end
  end

  # A RedisStore with a new prefix for each start, so two runs never share a record. At exit,
  # the app deletes the keys of its prefix, and no other key.
  def redis_store
    require "redis"
    redis = Redis.new(url: ENV.fetch("FW_IDEM_REDIS_URL"))
    prefix = "fw-idem-ruby-conformance:#{SecureRandom.hex(8)}:"
    at_exit do
      keys = redis.scan_each(match: "#{prefix}*").to_a
      keys.each_slice(500) { |slice| redis.del(*slice) }
    rescue Redis::BaseError => e
      warn "The conformance app did not delete the keys of #{prefix}: #{e.message}"
    end
    Formwright::Idempotency::RedisStore.new(redis, prefix: prefix)
  end

  # The calls of the handler for each path, for each thread of the server.
  class Counts
    def initialize
      @counts = Hash.new(0)
      @lock = Mutex.new
    end

    def increment(path) = @lock.synchronize { @counts[path] += 1 }
    def [](path) = @lock.synchronize { @counts[path] }
  end

  COUNTS = Counts.new

  # The handler: it counts the call for the path, waits X-Respond-Delay milliseconds, raises
  # for X-Respond-Throw, then answers X-Respond-Status (default 201) with a JSON body and a
  # padding of X-Respond-Size characters.
  #
  # @param request_method [String]
  # @param path [String] the path as received
  # @param body [String] the raw body
  # @param header [#call] gives the value of a request header, or nil
  # @return [Array(Integer, Hash, String)] the status, the headers and the body
  def answer(request_method, path, body, header)
    count = COUNTS.increment(path)
    delay = header.call("X-Respond-Delay").to_i
    sleep(delay / 1000.0) if delay.positive?
    raise "X-Respond-Throw" unless header.call("X-Respond-Throw").to_s.empty?

    status = (header.call("X-Respond-Status") || 201).to_i
    headers = {
      "content-type" => "application/json", "location" => "#{path}/#{count}", "etag" => %("#{count}"),
      "x-saved" => count.to_s, "x-request-id" => count.to_s, "set-cookie" => "session=#{count}"
    }
    json = JSON.generate({
                           count: count, method: request_method, path: path, bodySha256: Digest::SHA256.hexdigest(body),
                           bodyBytes: body.bytesize, padding: "x" * header.call("X-Respond-Size").to_i
                         })
    [status, headers, json]
  end

  # The count of a path, for GET /_conformance/count?path=<path>.
  def count_json(query_string)
    JSON.generate({ count: COUNTS[Rack::Utils.parse_query(query_string.to_s)["path"].to_s] })
  end

  # The conformance app as a plain Rack app.
  class RackApp
    def call(env)
      case env["PATH_INFO"]
      when "/_conformance/health" then [200, { "content-type" => "text/plain" }, ["ok"]]
      when "/_conformance/count"
        [200, { "content-type" => "application/json" }, [Conformance.count_json(env["QUERY_STRING"])]]
      else
        body = env["rack.input"]&.read.to_s.b
        header = ->(name) { env["HTTP_#{name.upcase.tr('-', '_')}"] }
        path = "#{env['SCRIPT_NAME']}#{env['PATH_INFO']}"
        status, headers, json = Conformance.answer(env["REQUEST_METHOD"], path, body, header)
        [status, headers, [json]]
      end
    end
  end
end
