# frozen_string_literal: true

module Formwright
  module Idempotency
    class Middleware
      # A request body that gives a prefix that the middleware read, then the rest of the input.
      # The middleware uses it for an input that cannot rewind.
      class PrefixedInput
        def initialize(prefix, rest)
          @prefix = StringIO.new(prefix)
          @rest = rest
        end

        def read(length = nil, buffer = nil)
          data = length.nil? ? read_all : read_length(length)
          return data unless buffer

          buffer.replace(data.to_s)
          data && buffer
        end

        def gets
          line = @prefix.gets
          return @rest.gets unless line

          rest = line.end_with?("\n") ? nil : @rest.gets
          rest ? line + rest : line
        end

        def each
          while (line = gets)
            yield line
          end
        end

        def close
          @rest.close if @rest.respond_to?(:close)
        end

        private

        def read_all
          @prefix.read + @rest.read.to_s.b
        end

        def read_length(length)
          chunk = @prefix.read(length) || "".b
          chunk << @rest.read(length - chunk.bytesize).to_s.b unless chunk.bytesize >= length
          chunk.empty? && length.positive? ? nil : chunk
        end
      end
    end
  end
end
