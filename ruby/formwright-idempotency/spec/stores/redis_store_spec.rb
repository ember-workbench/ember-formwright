# frozen_string_literal: true

require "spec_helper"
require "redis"

# The Redis store against a real Redis. Each example has its own key prefix, and the examples
# delete only their own keys.
RSpec.describe Formwright::Idempotency::RedisStore, :redis do
  let(:redis) { Redis.new(url: ENV.fetch("FW_IDEM_REDIS_URL")) }
  let(:prefix) { "fw-idem-spec:#{SecureRandom.hex(6)}:" }
  let(:store) { described_class.new(redis, prefix: prefix) }

  # Redis keeps the expiry, so the examples wait.
  def advance(seconds) = sleep(seconds)

  after do
    keys = redis.keys("#{prefix}*")
    redis.del(*keys) unless keys.empty?
    redis.close
  end

  it_behaves_like "an idempotency store"

  it "keeps one key with the shared JSON shape and the lock timeout" do
    claim = store.claim("a" * 64, "f" * 64, 60)
    value = JSON.parse(redis.get("#{prefix}#{'a' * 64}"))
    expect(value).to eq("v" => 1, "state" => "in-flight", "fingerprint" => "f" * 64, "token" => claim.token)
    expect(redis.pttl("#{prefix}#{'a' * 64}")).to be_between(59_000, 60_000)

    response = Formwright::Idempotency::SavedResponse.new(status: 201, headers: [%w[location /orders/41]], body: "{}".b)
    store.complete("a" * 64, claim.token, response, 86_400)
    raw = redis.get("#{prefix}#{'a' * 64}")
    expect(raw).to start_with('{"v":1,"state":"completed","fingerprint":"ffff')
    expect(JSON.parse(raw)).to eq(
      "v" => 1, "state" => "completed", "fingerprint" => "f" * 64, "token" => claim.token,
      "response" => { "status" => 201, "headers" => [%w[location /orders/41]], "body" => "e30=" }
    )
    expect(redis.pttl("#{prefix}#{'a' * 64}")).to be_between(86_399_000, 86_400_000)
  end

  it "reads a completed record that another engine wrote" do
    shared = '{"v":1,"state":"completed","fingerprint":"abc","token":"t","response":' \
             '{"status":201,"headers":[["location","/orders/41"]],"body":"eyJpZCI6NDF9"}}'
    redis.set("#{prefix}k", shared)
    expect(store.claim("k", "abc", 60)).to eq(
      Formwright::Idempotency::Claim.completed(
        "abc", Formwright::Idempotency::SavedResponse.new(status: 201, headers: [%w[location /orders/41]],
                                                          body: '{"id":41}'.b)
      )
    )
  end

  it "uses the prefix idempotency: by default" do
    expect(described_class.new(redis).prefix).to eq("idempotency:")
  end

  it "takes a connection pool" do
    pool = Struct.new(:client) { def with = yield(client) }.new(redis)
    pooled = described_class.new(pool, prefix: prefix)
    expect(pooled.claim("k", "fp", 60).outcome).to eq(:claimed)
    expect(pooled.claim("k", "fp", 60).outcome).to eq(:in_flight)
  end

  it "loads its scripts again after SCRIPT FLUSH" do
    claim = store.claim("k", "fp", 60)
    redis.script(:flush)
    store.release("k", claim.token)
    expect(store.claim("k", "fp", 60).outcome).to eq(:claimed)
  end

  it "FR-14: 50 claims from two processes that share Redis give exactly one claimed" do
    key = SecureRandom.hex(32)
    shared_prefix = prefix
    readers = Array.new(2) do
      reader, writer = IO.pipe
      fork do
        reader.close
        child = described_class.new(Redis.new(url: ENV.fetch("FW_IDEM_REDIS_URL")), prefix: shared_prefix)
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
