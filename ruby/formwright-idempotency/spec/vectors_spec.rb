# frozen_string_literal: true

require "spec_helper"

# Each pure part of the engine against the shared vectors in protocol/vectors. The engines of
# the other languages load the same files.
RSpec.describe Formwright::Idempotency, "with the protocol vectors" do
  idempotency = described_class

  it "reads protocol version 1" do
    expect(File.read(File.join(VECTORS, "..", "VERSION")).strip).to eq(idempotency::PROTOCOL_VERSION.to_s)
  end

  describe "keys.json" do
    load_vectors("keys").fetch("cases").each do |c|
      it c.fetch("name") do
        parsed = idempotency.parse_key(c.fetch("header"))
        expected = c.fetch("expected")
        expect(parsed.result.to_s).to eq(expected.fetch("result"))
        expect(parsed.key).to eq(expected["key"])
      end
    end
  end

  describe "store-key.json" do
    data = load_vectors("store-key")

    data.fetch("scopes").each do |c|
      it "scope: #{c.fetch('name')}" do
        expect(idempotency.default_scope(c["user"], c["authorization"])).to eq(c.fetch("expected"))
      end
    end

    data.fetch("storeKeys").each do |c|
      it "store key: #{c.fetch('name')}" do
        actual = idempotency.store_key(c.fetch("scope"), c.fetch("method"), c.fetch("path"), c.fetch("key"))
        expect(actual).to eq(c.fetch("expected"))
        expect(idempotency.sha256_hex(c.fetch("input"))).to eq(c.fetch("expected"))
      end
    end
  end

  describe "fingerprint.json" do
    load_vectors("fingerprint").fetch("cases").each do |c|
      it c.fetch("name") do
        body = c.key?("bodyBase64") ? Base64.strict_decode64(c.fetch("bodyBase64")) : c.fetch("body", "").b
        actual = idempotency.fingerprint(
          request_method: c.fetch("method"), target: c.fetch("target"), content_type: c["contentType"], body: body
        )
        expected = c.fetch("expected")
        expect(actual).to eq(expected.fetch("fingerprint"))
        boundary = idempotency.boundary_of(c["contentType"])
        parts = boundary && idempotency.multipart_parts(body, boundary)
        expect(parts.nil? ? "raw" : "multipart").to eq(expected.fetch("canonical"))
        expect(parts.map { |part| idempotency.sha256_hex(part) }).to eq(expected.fetch("partDigests")) if parts
      end
    end
  end

  describe "response.json" do
    data = load_vectors("response")

    it "the replay header" do
      expect(idempotency::REPLAYED_HEADER).to eq(data.fetch("replayHeader"))
    end

    it "the defaults" do
      defaults = data.fetch("defaults")
      expect(idempotency::DEFAULTS.fetch(:methods)).to eq(defaults.fetch("methods"))
      expect(idempotency::DEFAULTS.fetch(:ttl)).to eq(defaults.fetch("ttlSeconds"))
      expect(idempotency::DEFAULTS.fetch(:lock_timeout)).to eq(defaults.fetch("lockTimeoutSeconds"))
      expect(idempotency::DEFAULTS.fetch(:max_body_bytes)).to eq(defaults.fetch("maxBodyBytes"))
      expect(idempotency::DEFAULTS.fetch(:max_response_bytes)).to eq(defaults.fetch("maxResponseBytes"))
      expect([idempotency::SAVED_HEADERS, idempotency::NEVER_SAVED_HEADERS])
        .to eq([data.fetch("savedHeaders"), data.fetch("neverSaved")])
    end

    data.fetch("statuses").each do |c|
      it "status #{c.fetch('status')}, saveServerErrors #{c.fetch('saveServerErrors')}" do
        decision = idempotency.save_decision(c.fetch("status"), c.fetch("saveServerErrors"))
        expect(decision.to_s).to eq(c.fetch("expected"))
      end
    end

    data.fetch("headers").each do |c|
      it "headers: #{c.fetch('name')}" do
        expect(idempotency.saved_headers(c.fetch("headers"), c.fetch("saveHeaders"))).to eq(c.fetch("expected"))
      end
    end

    data.fetch("bodies").each do |c|
      it "body: #{c.fetch('name')}" do
        kept = idempotency.fits_response_limit?(c.fetch("bodyBytes"), c.fetch("maxResponseBytes"))
        expect(kept ? "kept" : "empty").to eq(c.fetch("expected"))
      end
    end
  end

  describe "problems.json" do
    data = load_vectors("problems")

    data.fetch("problems").each do |p|
      it p.fetch("name") do
        response = idempotency.problem_response(p.fetch("name"))
        expect(response.status).to eq(p.fetch("status"))
        expected_headers = data.fetch("headers").merge(p.fetch("headers")).transform_keys(&:downcase)
        expect(response.headers.to_h).to eq(expected_headers)
        expect(JSON.parse(response.body)).to eq(p.fetch("body"))
      end
    end
  end
end
