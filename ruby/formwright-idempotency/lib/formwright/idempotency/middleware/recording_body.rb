# frozen_string_literal: true

module Formwright
  module Idempotency
    class Middleware
      # A response body with +each+ and no +to_ary+: the record is saved when the server has
      # read each chunk, and released when the body raises.
      class RecordingBody
        def initialize(body, limit, &done)
          @body = body
          @limit = limit
          @done = done
          @buffer = String.new(encoding: Encoding::BINARY)
        end

        def each
          @body.each do |chunk|
            buffer(chunk)
            yield chunk
          end
          done(@buffer || "".b)
        rescue Exception # rubocop:disable Lint/RescueException -- a timeout of the server releases the record too
          # Release the record, then raise the exception again.
          done(nil)
          raise
        end

        def close
          @body.close if @body.respond_to?(:close)
        ensure
          done("".b)
        end

        private

        # Keeps the chunk while the body is under the limit. A bigger body drops the buffer.
        def buffer(chunk)
          @buffer = nil unless @buffer && @buffer.bytesize + chunk.bytesize <= @limit
          @buffer << chunk.b if @buffer
        end

        def done(bytes)
          already = @finished
          @finished = true
          @done.call(bytes) unless already
        end
      end
    end
  end
end
