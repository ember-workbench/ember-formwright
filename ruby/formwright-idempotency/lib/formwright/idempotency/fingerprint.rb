# frozen_string_literal: true

require "openssl"
require "stringio"

module Formwright
  # The fingerprint of a request (FR-3 of the protocol page).
  module Idempotency
    CRLF = "\r\n".b.freeze
    DASH = 0x2d
    WHITESPACE = /\A[\t\n\v\f\r ]+|[\t\n\v\f\r ]+\z/
    # The fingerprint hashes a big part in reads of this size, so it does not copy the part.
    READ_SIZE = 64 * 1024
    private_constant :CRLF, :DASH, :WHITESPACE, :READ_SIZE

    module_function

    # The boundary of a multipart/form-data content type. The compare of the media type and of
    # the parameter name ignores case, and a boundary in quotes loses its quotes.
    #
    # @param content_type [String, nil] the value of the Content-Type header
    # @return [String, nil] the boundary, or nil for another media type or no boundary parameter
    def boundary_of(content_type)
      return nil if content_type.nil? || content_type.empty?

      type, *parameters = content_type.split(";", -1)
      return nil unless type.to_s.gsub(WHITESPACE, "").downcase == "multipart/form-data"

      parameters.each do |parameter|
        equals = parameter.index("=")
        next if equals.nil? || parameter[0, equals].gsub(WHITESPACE, "").downcase != "boundary"

        return boundary_value(parameter[(equals + 1)..])
      end
      nil
    end

    # The value of a boundary parameter, with no white space and no quotes. An empty value is nil.
    def boundary_value(raw)
      value = raw.gsub(WHITESPACE, "")
      value = value[1...-1] if value.length >= 2 && value.start_with?('"') && value.end_with?('"')
      value.empty? ? nil : value
    end
    private_class_method :boundary_value

    # Splits a multipart/form-data body into its parts, without the boundary lines. A browser
    # makes a new boundary for each send, so the fingerprint uses the parts only (FR-3a of the
    # protocol page).
    #
    # @param body [String] the raw body
    # @param boundary [String] the boundary from {boundary_of}
    # @return [Array<String>, nil] the bytes of each part (headers and content), or nil when the
    #   body has no delimiter or no closing delimiter
    def multipart_parts(body, boundary)
      body = body.b unless body.encoding == Encoding::BINARY
      multipart_ranges(body, boundary)&.map { |start, length| body.byteslice(start, length) }
    end

    # The byte ranges of the parts of a multipart/form-data body, as {multipart_parts} finds them.
    #
    # @param body [String] the raw body, in the binary encoding
    # @param boundary [String] the boundary from {boundary_of}
    # @return [Array<Array(Integer, Integer)>, nil] the start and the length of each part, or nil
    def multipart_ranges(body, boundary)
      delimiter = "--#{boundary}".b
      position = first_position(body, delimiter)
      return nil if position.nil?

      collect_ranges(body, delimiter, position)
    end

    # The position of the first delimiter line: 0, or the byte after the line feed that goes
    # before the first delimiter. nil when the body has no delimiter.
    def first_position(body, delimiter)
      return 0 if body.start_with?(delimiter)

      found = body.index(CRLF + delimiter)
      found && (found + 2)
    end
    private_class_method :first_position

    def collect_ranges(body, delimiter, position)
      ranges = []
      loop do
        position += delimiter.bytesize
        return ranges if body.getbyte(position) == DASH && body.getbyte(position + 1) == DASH

        range = next_range(body, delimiter, position)
        return unless range

        ranges << range
        position = range[0] + range[1] + 2
      end
    end
    private_class_method :collect_ranges

    # The start and the length of the part after the delimiter at +position+, or nil when the
    # body has no closing delimiter.
    def next_range(body, delimiter, position)
      line_end = body.index(CRLF, position)
      return unless line_end

      start = line_end + 2
      finish = body.index(CRLF + delimiter, start)
      finish && [start, finish - start]
    end
    private_class_method :next_range

    # The fingerprint of a request: the hex SHA-256 of the method, the target and the body,
    # with a line feed after the method and after the target. For multipart/form-data, the body
    # is "multipart/form-data" LF, then the hex SHA-256 of each part and LF.
    #
    # @param request_method [String] the request method; it is put in upper case
    # @param target [String] the request target as received: the path and the query string
    # @param content_type [String, nil] the value of the Content-Type header
    # @param body [String] the raw body bytes
    # @return [String] 64 lower-case hex characters
    def fingerprint(request_method:, target:, body:, content_type: nil)
      body = multipart_summary(body, content_type) || body
      digest = OpenSSL::Digest.new("SHA256")
      # The digest reads the bytes of each string, whatever its encoding, so the body is not copied.
      digest << request_method.to_s.upcase << "\n" << target.to_s << "\n" << body
      digest.hexdigest
    end

    # The text that stands for a multipart/form-data body in the fingerprint, or nil for another
    # body.
    def multipart_summary(body, content_type)
      boundary = boundary_of(content_type)
      return nil unless boundary

      bytes = body.encoding == Encoding::BINARY ? body : body.b
      ranges = multipart_ranges(bytes, boundary)
      return nil unless ranges

      parts = ranges.map { |start, length| "#{part_digest(bytes, start, length)}\n" }
      "multipart/form-data\n#{parts.join}"
    end
    private_class_method :multipart_summary

    # The hex SHA-256 of a range of the body. A big range goes through one buffer, because
    # String#byteslice copies a range in the middle of a string.
    def part_digest(body, start, length)
      return sha256_hex(body.byteslice(start, length)) if length <= READ_SIZE

      digest = OpenSSL::Digest.new("SHA256")
      input = StringIO.new(body)
      input.pos = start
      buffer = String.new(capacity: READ_SIZE, encoding: Encoding::BINARY)
      remaining = length
      while remaining.positive? && input.read([READ_SIZE, remaining].min, buffer)
        digest << buffer
        remaining -= buffer.bytesize
      end
      digest.hexdigest
    end
    private_class_method :part_digest
  end
end
