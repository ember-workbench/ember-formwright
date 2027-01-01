# frozen_string_literal: true

require "active_record"
require "json"
require "securerandom"

module Formwright
  module Idempotency
    # A store in a SQL database, through ActiveRecord: PostgreSQL or SQLite. Each record is one
    # row of the idempotency_records table. Make the table with
    # +rails generate formwright:idempotency:install+.
    #
    # The claim is atomic: one INSERT ... ON CONFLICT DO UPDATE ... WHERE expires_at < now, then
    # a read of the row when another request holds it. The clock of the app gives now, so the
    # app servers need the same time.
    class ActiveRecordStore
      ATTEMPTS = 5
      # The data of one claim: the key, the fingerprint, the token and the lock time in milliseconds.
      Attempt = Data.define(:store_key, :fingerprint, :token, :lock)
      private_constant :ATTEMPTS, :Attempt

      # @param model [Class, nil] an ActiveRecord model of the table. The default is
      #   +ActiveRecordStore::Record+, the idempotency_records table on the connection of
      #   ActiveRecord::Base. Give a model to use another table or another database.
      # @param now [#call, nil] the clock in epoch milliseconds; tests give a fake one
      def initialize(model: nil, now: nil)
        @model = model
        @now = now || -> { Process.clock_gettime(Process::CLOCK_REALTIME, :millisecond) }
      end

      # @return [Class] the ActiveRecord model of the table
      def model
        @model ||= begin
          require_relative "active_record_store/record"
          Record
        end
      end

      # (see Store)
      def claim(store_key, fingerprint, lock_timeout)
        attempt = Attempt.new(store_key: store_key, fingerprint: fingerprint, token: SecureRandom.hex(16),
                              lock: Store.milliseconds(lock_timeout))
        found = model.uncached do
          model.connection_pool.with_connection { |connection| claim_on(connection, attempt) }
        end
        found || raise(StoreError, "the claim of #{store_key} found no record after #{ATTEMPTS} tries")
      end

      # (see Store)
      def complete(store_key, token, response, ttl)
        headers = JSON.generate(response.headers.map { |pair| pair.map { |part| text(part) } })
        model.connection_pool.with_connection do
          model.where(store_key: store_key, token: token, state: "in-flight").update_all(
            state: "completed", status: response.status, headers: headers, body: response.body.b,
            expires_at: @now.call + Store.milliseconds(ttl)
          )
        end
        nil
      end

      # (see Store)
      def release(store_key, token)
        model.connection_pool.with_connection do
          model.where(store_key: store_key, token: token, state: "in-flight").delete_all
        end
        nil
      end

      # Deletes the expired records. A claim replaces an expired record of its own key, but the
      # other expired rows stay until a job calls this method.
      #
      # @return [Integer] the number of deleted rows
      def delete_expired
        model.connection_pool.with_connection do
          model.where(model.arel_table[:expires_at].lt(@now.call)).delete_all
        end
      end

      private

      def check(connection)
        return if @checked

        unless connection.adapter_name.match?(/postg|sqlite/i)
          raise StoreError, "ActiveRecordStore supports PostgreSQL and SQLite, not #{connection.adapter_name}"
        end

        @checked = true
      end

      # Tries to claim the key with one connection: a claim, the claim of another request, or nil.
      def claim_on(connection, attempt)
        check(connection)
        ATTEMPTS.times do
          sql = claim_sql(connection, attempt, @now.call)
          return Claim.claimed(attempt.token) if connection.update(sql, "Idempotency claim") == 1

          # The row can go away between the INSERT and the read: then try again.
          row = model.where(store_key: attempt.store_key).pick(:state, :fingerprint, :status, :headers, :body)
          return claim_of(row) if row
        end
        nil
      end

      def claim_sql(connection, attempt, now)
        table = connection.quote_table_name(model.table_name)
        column = ->(name) { connection.quote_column_name(name) }
        columns = %w[store_key fingerprint state token status headers body expires_at].map(&column).join(", ")
        values = [attempt.store_key, attempt.fingerprint, "in-flight", attempt.token, nil, "[]", nil,
                  Integer(now + attempt.lock)].map { |value| connection.quote(value) }.join(", ")
        updates = %w[fingerprint state token status headers body expires_at]
                  .map { |name| "#{column.call(name)} = excluded.#{column.call(name)}" }.join(", ")
        "INSERT INTO #{table} (#{columns}) VALUES (#{values}) ON CONFLICT (#{column.call('store_key')}) " \
          "DO UPDATE SET #{updates} WHERE #{table}.#{column.call('expires_at')} < #{Integer(now)}"
      end

      def claim_of(row)
        state, fingerprint, status, headers, body = row
        # A char(64) column of PostgreSQL pads a shorter value with spaces.
        fingerprint = fingerprint.rstrip
        case state
        when "in-flight" then Claim.in_flight(fingerprint)
        when "completed"
          response = SavedResponse.new(status: status, headers: JSON.parse(headers), body: body.to_s.b)
          Claim.completed(fingerprint, response)
        else raise StoreError, "a record has the unknown state #{state.inspect}"
        end
      end

      def text(value)
        value = value.to_s
        value = value.dup.force_encoding(Encoding::UTF_8) unless value.encoding == Encoding::UTF_8
        value.valid_encoding? ? value : value.scrub
      end
    end
  end
end
