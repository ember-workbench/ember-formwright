# frozen_string_literal: true

require "spec_helper"
require "stringio"

# The request body that the middleware gives the handler when the input cannot rewind: the bytes
# that the middleware read, then the rest of the input.
RSpec.describe Formwright::Idempotency::Middleware::PrefixedInput do
  # An input with no close method.
  let(:open_input) do
    Class.new do
      def initialize(text)
        @io = StringIO.new(text)
      end

      def read(*args)
        @io.read(*args)
      end

      def gets
        @io.gets
      end
    end
  end

  def prefixed(prefix, rest)
    described_class.new(prefix.b, StringIO.new(rest.b))
  end

  describe "#read" do
    it "with no length, gives the prefix, then the rest" do
      expect(prefixed("ab", "cd").read).to eq("abcd")
    end

    it "with a length, goes on from the prefix into the rest" do
      input = prefixed("abc", "defg")
      expect([input.read(2), input.read(3), input.read(10)]).to eq(%w[ab cde fg])
    end

    it "with a length, gives nil at the end, and an empty string for a length of 0" do
      input = prefixed("a", "b")
      expect([input.read(5), input.read(1), input.read(0)]).to eq(["ab", nil, ""])
    end

    it "with a buffer, puts the bytes in the buffer and gives the buffer" do
      input = prefixed("abc", "d")
      buffer = +"old"
      expect([input.read(2, buffer).equal?(buffer), buffer]).to eq([true, "ab"])
    end

    it "with a buffer, empties the buffer and gives nil at the end" do
      input = prefixed("", "")
      buffer = +"old"
      expect([input.read(2, buffer), buffer]).to eq([nil, ""])
    end
  end

  describe "#gets" do
    it "gives a line of the prefix" do
      expect(prefixed("ab\ncd\n", "ef\n").gets).to eq("ab\n")
    end

    it "joins a prefix with no line end to the first line of the rest" do
      input = prefixed("ab", "cd\nef\n")
      expect([input.gets, input.gets, input.gets]).to eq(["abcd\n", "ef\n", nil])
    end

    it "gives the prefix as it is when the rest is empty" do
      expect(prefixed("ab", "").gets).to eq("ab")
    end

    it "goes on with the lines of the rest after the prefix" do
      input = prefixed("ab\n", "cd\nef")
      expect([input.gets, input.gets, input.gets, input.gets]).to eq(["ab\n", "cd\n", "ef", nil])
    end
  end

  describe "#each" do
    it "gives each line of the prefix and of the rest" do
      lines = []
      prefixed("ab\ncd", "ef\ngh\n").each { |line| lines << line }
      expect(lines).to eq(%W[ab\n cdef\n gh\n])
    end
  end

  describe "#close" do
    it "closes the rest" do
      rest = StringIO.new("x")
      described_class.new("a", rest).close
      expect(rest.closed?).to eq(true)
    end

    it "does not need a close method of the rest" do
      expect(described_class.new("a", open_input.new("x")).close).to be_nil
    end
  end
end
