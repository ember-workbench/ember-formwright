# frozen_string_literal: true

require "spec_helper"
require "active_record"
require "tmpdir"

# Models of the spec, one for each database, so SQLite and Postgres run in the same process.
class SqliteSpecBase < ActiveRecord::Base
  self.abstract_class = true
end

class SqliteSpecRecord < SqliteSpecBase
  self.table_name = "idempotency_records"
end

class PostgresSpecBase < ActiveRecord::Base
  self.abstract_class = true
end

class PostgresSpecRecord < PostgresSpecBase
  self.table_name = "idempotency_records"
end

RSpec.describe Formwright::Idempotency::ActiveRecordStore do
  idempotency = Formwright::Idempotency

  let(:clock) { FakeClock.new(1_796_000_000_000) }

  def advance(seconds) = clock.advance(seconds)

  shared_examples "the SQL table" do
    it "has the columns of the plan, with store_key as the primary key" do
      columns = model.columns.to_h { |column| [column.name, [column.type, column.null]] }
      expect(columns).to eq(
        "store_key" => [:string, false], "fingerprint" => [:string, false], "state" => [:string, false],
        "token" => [:string, false], "status" => [:integer, true], "headers" => [:text, false],
        "body" => [:binary, true], "expires_at" => [:integer, false]
      )
      expect(model.primary_key).to eq("store_key")
      expect(model.columns_hash.fetch("store_key").sql_type).to match(/char.*64/i)
    end

    it "keeps the record as the plan says: the state, the token, JSON headers and epoch milliseconds" do
      token = store.claim("a" * 64, "f" * 64, 60).token
      expect(model.find("a" * 64).attributes).to include(
        "fingerprint" => "f" * 64, "state" => "in-flight", "token" => token, "status" => nil, "body" => nil,
        "expires_at" => clock.call + 60_000
      )
      response = idempotency::SavedResponse.new(status: 201, headers: [%w[location /orders/41]], body: "{}".b)
      store.complete("a" * 64, token, response, 86_400)
      expect(model.find("a" * 64).attributes).to include(
        "state" => "completed", "status" => 201, "headers" => '[["location","/orders/41"]]', "body" => "{}",
        "expires_at" => clock.call + 86_400_000
      )
    end

    it "delete_expired removes the expired records only" do
      store.claim(SecureRandom.hex(32), "fp", 1)
      store.claim(SecureRandom.hex(32), "fp", 120)
      clock.advance(60)
      expect(store.delete_expired).to eq(1)
      expect(model.count).to eq(1)
    end
  end

  context "with SQLite" do
    let(:model) { SqliteSpecRecord }
    let(:store) { described_class.new(model: model, now: clock) }

    before(:context) do
      @folder = Dir.mktmpdir("fw-idem-sqlite")
      SqliteSpecBase.establish_connection(adapter: "sqlite3", database: File.join(@folder, "spec.sqlite3"),
                                          pool: 10, timeout: 10_000)
      Schema.create(SqliteSpecRecord)
    end

    after(:context) do
      SqliteSpecBase.remove_connection
      FileUtils.remove_entry(@folder)
    end

    before { model.delete_all }

    it_behaves_like "an idempotency store", exact_clock: true
    it_behaves_like "the SQL table"

    it "uses the table on the connection of ActiveRecord::Base by default" do
      ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: File.join(@folder, "base.sqlite3"))
      Schema.create(ActiveRecord::Base)
      store = described_class.new
      expect(store.model.table_name).to eq("idempotency_records")
      expect(store.claim("k" * 64, "fp", 60).outcome).to eq(:claimed)
      expect(store.claim("k" * 64, "fp", 60).outcome).to eq(:in_flight)
    ensure
      ActiveRecord::Base.remove_connection
    end
  end

  context "with PostgreSQL", :postgres do
    let(:model) { PostgresSpecRecord }
    let(:store) { described_class.new(model: model, now: clock) }

    before(:context) do
      PostgresSpecBase.establish_connection(url: ENV.fetch("FW_IDEM_POSTGRES_URL"), pool: 10)
      Schema.create(PostgresSpecRecord)
    end

    after(:context) { PostgresSpecBase.remove_connection }

    before { model.delete_all }

    it_behaves_like "an idempotency store", exact_clock: true
    it_behaves_like "the SQL table"

    it "FR-14: 50 claims from two processes that share the database give exactly one claimed" do
      key = SecureRandom.hex(32)
      readers = Array.new(2) do
        reader, writer = IO.pipe
        fork do
          reader.close
          child = described_class.new(model: PostgresSpecRecord)
          outcomes = Array.new(25) { Thread.new { child.claim(key, "fp", 60).outcome } }.map(&:value)
          writer.write(JSON.generate(outcomes))
          writer.close
          exit!(0)
        end
        writer.close
        reader
      end
      outcomes = readers.flat_map { |reader| JSON.parse(reader.read) }
      Process.waitall
      expect(outcomes.tally).to eq("claimed" => 1, "in_flight" => 49)
    end
  end

  it "refuses a database that it does not support" do
    connection = Struct.new(:adapter_name).new("Mysql2")
    pool = Struct.new(:connection) { def with_connection = yield(connection) }.new(connection)
    model = Struct.new(:connection_pool) { def uncached = yield }.new(pool)
    expect { described_class.new(model: model).claim("k", "fp", 60) }
      .to raise_error(idempotency::StoreError, /PostgreSQL and SQLite/)
  end
end
