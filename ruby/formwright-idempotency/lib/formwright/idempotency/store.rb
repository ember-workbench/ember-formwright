# frozen_string_literal: true

module Formwright
  module Idempotency
    # A response as the store keeps it and as the middleware replays it.
    #
    # - +status+: the HTTP status.
    # - +headers+: the kept headers, an array of [name, value] with lower-case names, in the
    #   order of the response.
    # - +body+: the body bytes. It is empty when the response was over max_response_bytes.
    SavedResponse = Data.define(:status, :headers, :body)

    # The result of a store claim.
    #
    # - +:claimed+: the caller owns the record and runs the handler. +token+ is set.
    # - +:in_flight+: another request runs the handler now. +fingerprint+ is set.
    # - +:completed+: a request finished. +fingerprint+ and +response+ are set.
    Claim = Data.define(:outcome, :token, :fingerprint, :response) do
      def self.claimed(token)
        new(outcome: :claimed, token: token, fingerprint: nil, response: nil)
      end

      def self.in_flight(fingerprint)
        new(outcome: :in_flight, token: nil, fingerprint: fingerprint, response: nil)
      end

      def self.completed(fingerprint, response)
        new(outcome: :completed, token: nil, fingerprint: fingerprint, response: response)
      end

      def claimed?
        outcome == :claimed
      end

      def in_flight?
        outcome == :in_flight
      end

      def completed?
        outcome == :completed
      end
    end

    # A store failed to keep the contract, for example a claim that found no record after
    # several tries.
    class StoreError < StandardError; end

    # The store contract (FR-8 of the protocol page). Each store has three methods. Each time
    # is in seconds.
    #
    # - +claim(store_key, fingerprint, lock_timeout)+ is atomic. With no live record, it writes
    #   an in-flight record with a new random token that expires after +lock_timeout+, and
    #   returns +Claim.claimed(token)+. Else it returns the state and the fingerprint of the
    #   record, and the response of a completed record.
    # - +complete(store_key, token, response, ttl)+ saves the response. The record then expires
    #   after +ttl+.
    # - +release(store_key, token)+ deletes the record, so that the next request runs the
    #   handler.
    #
    # +complete+ and +release+ change the record only when it is in flight and has the same
    # token, so a request whose lock expired cannot overwrite a newer one. A record is live until
    # its expiry time, and that time included.
    module Store
      # @param seconds [Numeric] a time in seconds, for example a ttl
      # @return [Integer] the time in milliseconds, at least 1
      def self.milliseconds(seconds)
        [(seconds.to_f * 1000).round, 1].max
      end
    end
  end
end
