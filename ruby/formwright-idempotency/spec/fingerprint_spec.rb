# frozen_string_literal: true

require "spec_helper"
require "digest"

# The fingerprint of a big body. fingerprint.json of the protocol has the rules; these examples
# check the size and the cost.
RSpec.describe "Formwright::Idempotency.fingerprint of a big body" do
  idempotency = Formwright::Idempotency

  let(:boundary) { "fw-spec-#{'b' * 24}" }

  def multipart(boundary, *parts)
    body = parts.map { |part| "--#{boundary}\r\n".b + part.b + "\r\n".b }.join
    body + "--#{boundary}--\r\n".b
  end

  def expected(target, *parts)
    canonical = "multipart/form-data\n" + parts.map { |part| "#{Digest::SHA256.hexdigest(part)}\n" }.join
    Digest::SHA256.hexdigest("POST\n#{target}\n#{canonical}")
  end

  it "a part that is bigger than one read has the digest of all its bytes" do
    big = "Content-Disposition: form-data; name=\"file\"\r\n\r\n".b + Random.bytes(300_000)
    small = "Content-Disposition: form-data; name=\"note\"\r\n\r\nFW-2".b
    body = multipart(boundary, big, small)
    actual = idempotency.fingerprint(request_method: "POST", target: "/uploads", body: body,
                                     content_type: "multipart/form-data; boundary=#{boundary}")
    expect(actual).to eq(expected("/uploads", big, small))
  end

  it "the fingerprint of a 10 MiB multipart body does not copy the body" do
    body = multipart(boundary, "Content-Disposition: form-data; name=\"file\"\r\n\r\n".b + Random.bytes(10 * 1024 * 1024))
    content_type = "multipart/form-data; boundary=#{boundary}"
    idempotency.fingerprint(request_method: "POST", target: "/uploads", body: body, content_type: content_type)
    GC.start
    GC.disable
    before = GC.stat(:malloc_increase_bytes)
    idempotency.fingerprint(request_method: "POST", target: "/uploads", body: body, content_type: content_type)
    allocated = GC.stat(:malloc_increase_bytes) - before
    GC.enable
    expect(allocated).to be < 1024 * 1024
  end
end

# The boundary of a multipart/form-data content type. fingerprint.json of the protocol has the
# main cases; these examples check the cases that the vectors leave out.
RSpec.describe "Formwright::Idempotency.boundary_of" do
  idempotency = Formwright::Idempotency

  it "gives the value of the boundary parameter, with no white space" do
    expect(idempotency.boundary_of("multipart/form-data; boundary= abc ")).to eq("abc")
  end

  it "takes the quotes off a boundary in quotes" do
    expect(idempotency.boundary_of('multipart/form-data; boundary="a b"')).to eq("a b")
  end

  it "skips a parameter with no equals sign, and a parameter with another name" do
    expect(idempotency.boundary_of("multipart/form-data; charset; name=x; boundary=abc")).to eq("abc")
  end

  it "gives nil for an empty boundary, also in quotes, and does not look at the next parameter" do
    expect(idempotency.boundary_of("multipart/form-data; boundary=; boundary=abc")).to be_nil
    expect(idempotency.boundary_of('multipart/form-data; boundary=""')).to be_nil
  end

  it "keeps a quote that has no closing quote" do
    expect(idempotency.boundary_of('multipart/form-data; boundary="')).to eq('"')
  end

  it "gives nil for another media type, for an empty value and for nil" do
    expect([idempotency.boundary_of("multipart/mixed; boundary=abc"), idempotency.boundary_of(""),
            idempotency.boundary_of(nil)]).to eq([nil, nil, nil])
  end
end

# The parts of a multipart/form-data body. fingerprint.json of the protocol has the cases of a
# body with no delimiter and with no closing delimiter; these examples check the edges.
RSpec.describe "Formwright::Idempotency.multipart_parts" do
  idempotency = Formwright::Idempotency

  it "gives the parts of a body that starts with a delimiter or with a preamble" do
    body = "--b\r\nA: 1\r\n\r\nx\r\n--b\r\nA: 2\r\n\r\ny\r\n--b--\r\n"
    expected = ["A: 1\r\n\r\nx", "A: 2\r\n\r\ny"]
    expect([idempotency.multipart_parts(body, "b"), idempotency.multipart_parts("junk\r\n#{body}", "b")])
      .to eq([expected, expected])
  end

  it "gives no parts for a body with only the closing delimiter, also after a preamble" do
    expect([idempotency.multipart_parts("--b--", "b"), idempotency.multipart_parts("junk\r\n--b--", "b")])
      .to eq([[], []])
  end

  it "reads a line that starts with one dash after the delimiter as a part" do
    expect(idempotency.multipart_parts("--b-\r\nA: 1\r\n\r\nx\r\n--b--", "b")).to eq(["A: 1\r\n\r\nx"])
  end

  it "gives nil when a part has no end of line, or no delimiter after it" do
    expect([idempotency.multipart_parts("--b", "b"), idempotency.multipart_parts("--b\r\nA: 1\r\n\r\nx", "b")])
      .to eq([nil, nil])
  end
end

# A body that is not multipart/form-data is hashed as it is, also when it looks like one.
RSpec.describe "Formwright::Idempotency.fingerprint of a body that only looks like multipart" do
  it "hashes the raw bytes when the content type is another one" do
    body = "----\r\nA: 1\r\n\r\nx\r\n------\r\n"
    actual = Formwright::Idempotency.fingerprint(request_method: "POST", target: "/x", body: body,
                                                 content_type: "text/plain")
    expect(actual).to eq(Digest::SHA256.hexdigest("POST\n/x\n#{body}"))
  end
end
