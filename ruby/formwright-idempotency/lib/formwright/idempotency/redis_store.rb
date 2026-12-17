# frozen_string_literal: true

require "digest"
require "json"
require "redis"
require "securerandom"

module Formwright
  module Idempotency
    # A store in Redis, for the redis gem. Each record is one key, +idempotency:<store key>+,
    # whose value is JSON of a fixed shape, so that the engines of two languages can share it:
    #
    #   {"v":1,"state":"in-flight","fingerprint":"<hex>","token":"<random>"}
    #   {"v":1,"state":"completed","fingerprint":"<hex>","token":"<random>",
    #    "response":{"status":201,"headers":[["location","/orders/41"]],"body":"<base64>"}}
    #
    # A claim is SET NX PX, else GET. Complete and release are Lua scripts that check the state
    # and the token. Redis keeps the expiry of each record.
    class RedisStore
      # Saves the response of an in-flight record that has the token. ARGV: the token, the JSON of
      # the response, the ttl in milliseconds.
      COMPLETE = <<~LUA
        local value = redis.call('GET', KEYS[1])
        if not value then return 0 end
        local record = cjson.decode(value)
        if record.state ~= 'in-flight' or record.token ~= ARGV[1] then return 0 end
        redis.call('SET', KEYS[1], '{"v":1,"state":"completed","fingerprint":' .. cjson.encode(record.fingerprint) ..
          ',"token":' .. cjson.encode(record.token) .. ',"response":' .. ARGV[2] .. '}', 'PX', ARGV[3])
        return 1
      LUA

      # Deletes an in-flight record that has the token. ARGV: the token.
      RELEASE = <<~LUA
        local value = redis.call('GET', KEYS[1])
        if not value then return 0 end
        local record = cjson.decode(value)
        if record.state ~= 'in-flight' or record.token ~= ARGV[1] then return 0 end
        redis.call('DEL', KEYS[1])
        return 1
      LUA

      SCRIPTS = { COMPLETE => Digest::SHA1.hexdigest(COMPLETE), RELEASE => Digest::SHA1.hexdigest(RELEASE) }.freeze
      ATTEMPTS = 5
      # The data of one claim: the key, the token, the JSON of the in-flight record, and the lock
      # time in milliseconds.
      Attempt = Data.define(:key, :token, :record, :lock)
      private_constant :SCRIPTS, :ATTEMPTS, :Attempt

      # @return [String] the prefix of each key
      attr_reader :prefix

      # @param redis [Redis, #with] a Redis client, or a connection pool that gives one
      # @param prefix [String] the prefix of each key
      def initialize(redis, prefix: "idempotency:")
        @redis = redis
        @prefix = prefix
      end

      # (see Store)
      def claim(store_key, fingerprint, lock_timeout)
        token = SecureRandom.hex(16)
        record = JSON.generate({ "v" => 1, "state" => "in-flight", "fingerprint" => fingerprint, "token" => token })
        attempt = Attempt.new(key: "#{@prefix}#{store_key}", token: token, record: record,
                              lock: Store.milliseconds(lock_timeout))
        found = with { |redis| claim_on(redis, attempt) }
        found || raise(StoreError, "the claim of #{store_key} found no record after #{ATTEMPTS} tries")
      end

      # (see Store)
      def complete(store_key, token, response, ttl)
        json = JSON.generate({
                               "status" => response.status,
                               "headers" => response.headers.map { |name, value| [text(name), text(value)] },
                               "body" => [response.body].pack("m0")
                             })
        script(COMPLETE, "#{@prefix}#{store_key}", [token, json, Store.milliseconds(ttl)])
        nil
      end

      # (see Store)
      def release(store_key, token)
        script(RELEASE, "#{@prefix}#{store_key}", [token])
        nil
      end

      private

      def with(&)
        @redis.respond_to?(:with) ? @redis.with(&) : yield(@redis)
      end

      # Tries to claim the key with one connection: a claim, the claim of another request, or nil.
      def claim_on(redis, attempt)
        ATTEMPTS.times do
          return Claim.claimed(attempt.token) if redis.set(attempt.key, attempt.record, nx: true, px: attempt.lock)

          # The record can expire or go away between SET and GET: then try again.
          value = redis.get(attempt.key)
          return parse(value) if value
        end
        nil
      end

      def parse(value)
        data = JSON.parse(value)
        case data["state"]
        when "in-flight" then Claim.in_flight(data.fetch("fingerprint"))
        when "completed"
          saved = data.fetch("response")
          Claim.completed(data.fetch("fingerprint"), SavedResponse.new(
                                                       status: saved.fetch("status"),
                                                       headers: saved.fetch("headers").map { |name, header| [name, header] },
                                                       body: saved.fetch("body").unpack1("m0")
                                                     ))
        else raise StoreError, "a record has the unknown state #{data['state'].inspect}"
        end
      end

      def script(source, key, argv)
        with do |redis|
          redis.evalsha(SCRIPTS.fetch(source), keys: [key], argv: argv)
        rescue Redis::CommandError => e
          raise unless e.message.start_with?("NOSCRIPT")

          redis.eval(source, keys: [key], argv: argv)
        end
      end

      # JSON needs UTF-8. A header value is ASCII in practice; other bytes become U+FFFD.
      def text(value)
        value = value.to_s
        value = value.dup.force_encoding(Encoding::UTF_8) unless value.encoding == Encoding::UTF_8
        value.valid_encoding? ? value : value.scrub
      end
    end
  end
end
