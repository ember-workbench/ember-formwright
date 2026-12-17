# frozen_string_literal: true

require "spec_helper"

# The response body that the middleware wraps when it has each and no to_ary: the record is saved
# when the server has read each chunk, and released when the body raises.
RSpec.describe Formwright::Idempotency::Middleware::RecordingBody do
  # A body with each and close that counts the closes.
  let(:source) do
    Class.new do
      attr_reader :closes

      def initialize(chunks)
        @chunks = chunks
        @closes = 0
      end

      def each(&)
        @chunks.each(&)
      end

      def close
        @closes += 1
      end
    end
  end

  let(:saved) { [] }

  def recording(body, limit)
    described_class.new(body, limit) { |bytes| saved << bytes }
  end

  it "gives each chunk, then saves the bytes of the body" do
    chunks = []
    recording(source.new(%w[ab cd]), 10).each { |chunk| chunks << chunk }
    expect([chunks, saved]).to eq([%w[ab cd], ["abcd"]])
  end

  it "saves a body that is as big as the limit" do
    recording(source.new(%w[ab cd]), 4).each { |_chunk| nil }
    expect(saved).to eq(["abcd"])
  end

  it "saves an empty body when the chunks are over the limit" do
    recording(source.new(%w[ab cd]), 3).each { |_chunk| nil }
    expect([saved, saved.first.encoding]).to eq([[""], Encoding::BINARY])
  end

  it "releases the record when the body raises, and raises again" do
    body = source.new(Enumerator.new { |out| out << "ab" && raise("lost") })
    expect { recording(body, 10).each { |_chunk| nil } }.to raise_error(RuntimeError, "lost")
    expect(saved).to eq([nil])
  end

  it "saves one time when close follows each" do
    inner = source.new(%w[ab])
    body = recording(inner, 10)
    body.each { |_chunk| nil }
    body.close
    expect([saved, inner.closes]).to eq([["ab"], 1])
  end

  it "saves an empty body when the server closes it before it reads a chunk" do
    inner = source.new(%w[ab])
    recording(inner, 10).close
    expect([saved, inner.closes]).to eq([[""], 1])
  end

  it "does not need a close method of the body" do
    body = recording(Struct.new(:chunks) { def each(&) = chunks.each(&) }.new(%w[ab]), 10)
    body.close
    expect(saved).to eq([""])
  end
end
