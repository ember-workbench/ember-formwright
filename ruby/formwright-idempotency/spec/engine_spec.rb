# frozen_string_literal: true

require "spec_helper"

# The engine with no framework: the seven steps of the protocol page, the events, and the
# save or release after the handler.
RSpec.describe Formwright::Idempotency::Engine do
  idempotency = Formwright::Idempotency
  let(:key) { "8e03978e-40d5-43e8-bc93-6894a57f9324" }
  let(:order) { '{"sku":"TBL-OAK-180","qty":1}' }
  let(:store) { idempotency::MemoryStore.new }
  let(:events) { [] }

  def engine(**options)
    described_class.new(store: store, on_event: ->(event) { events << event }, **options)
  end

  def request(engine, method: "POST", path: "/orders", query: "", header: %("#{key}"), body: order,
              content_type: "application/json", content_length: nil, scope: "anonymous")
    reads = 0
    read = lambda do
      reads += 1
      body.b
    end
    result = engine.begin(
      request_method: method, path: path, target: query.empty? ? path : "#{path}?#{query}",
      key: header, content_type: content_type, content_length: content_length,
      scope: -> { scope }, body: read
    )
    [result, reads]
  end

  def saved(status = 201, headers = [%w[Content-Type application/json], %w[Location /orders/41]], body = '{"id":41}')
    Formwright::Idempotency::SavedResponse.new(status: status, headers: headers, body: body.b)
  end

  it "FR-6: a new key proceeds with a ticket and reports claimed" do
    result, = request(engine)
    expect(result.action).to eq(:proceed)
    expect(result.ticket.store_key).to match(/\A\h{64}\z/)
    expect(result.ticket.token).not_to be_empty
    expect(events.map(&:type)).to eq(["claimed"])
  end

  it "FR-7: after finish, a retry replays the saved response with Idempotent-Replayed" do
    e = engine
    first, = request(e)
    e.finish(first.ticket, saved)
    retry_result, = request(e)
    expect(retry_result.action).to eq(:respond)
    expect(retry_result.response.status).to eq(201)
    expect(retry_result.response.headers).to eq(
      [%w[content-type application/json], %w[location /orders/41], %w[idempotent-replayed true]]
    )
    expect(retry_result.response.body).to eq('{"id":41}')
    expect(events.map(&:type)).to eq(%w[claimed saved replayed])
  end

  it "FR-8: a retry during the first request gets 409 in-progress" do
    e = engine
    request(e)
    result, = request(e)
    expect(result.action).to eq(:respond)
    expect(result.response).to eq(idempotency.problem_response("in-progress"))
    expect(events.last.type).to eq("in-progress")
  end

  it "FR-9: another body gets 422 key-reused, in flight and completed" do
    e = engine
    first, = request(e)
    in_flight, = request(e, body: '{"qty":2}')
    expect(in_flight.response.status).to eq(422)
    e.finish(first.ticket, saved)
    completed, = request(e, body: '{"qty":2}')
    expect(completed.response).to eq(idempotency.problem_response("key-reused"))
    expect(events.map(&:type)).to eq(%w[claimed key-reused saved key-reused])
  end

  it "protocol FR-3: another query string is another fingerprint" do
    e = engine
    first, = request(e, query: "draft=1")
    e.finish(first.ticket, saved)
    result, = request(e, query: "draft=2")
    expect(result.response.status).to eq(422)
  end

  it "FR-10: a required path refuses a request with no key, and reads no body" do
    result, reads = request(engine(required: ["/orders"]), header: nil)
    expect(result.response).to eq(idempotency.problem_response("missing-key"))
    expect(reads).to eq(0)
    expect(events.map(&:type)).to eq(["missing-key"])
  end

  it "FR-10: required true, a list of paths and a proc" do
    expect(request(engine(required: true), header: nil).first.response.status).to eq(400)
    expect(request(engine(required: ["/other"]), header: nil).first.action).to eq(:pass)
    by_method = engine(required: ->(path, method) { path == "/orders" && method == "POST" })
    expect(request(by_method, header: nil).first.response.status).to eq(400)
    expect(request(by_method, method: "PATCH", header: nil).first.action).to eq(:pass)
  end

  it "FR-10: a path that is not required passes with no key, and gives the reason" do
    result, reads = request(engine, header: "  ")
    expect(result.action).to eq(:pass)
    expect(result.reason).to eq(:missing_key)
    expect(reads).to eq(0)
    expect(events).to be_empty
  end

  it "FR-10: a key out of the format gets 400 invalid-key" do
    result, reads = request(engine, header: '"abc"')
    expect(result.response).to eq(idempotency.problem_response("invalid-key"))
    expect(reads).to eq(0)
    expect(events.map(&:type)).to eq(["invalid-key"])
  end

  it "a method out of the list passes, and the methods option adds one in any case" do
    result, = request(engine, method: "PUT")
    expect([result.action, result.reason]).to eq(%i[pass method])
    expect(request(engine(methods: %w[post put]), method: "put").first.action).to eq(:proceed)
  end

  it "FR-11: the scope, the method and the path make the store key" do
    e = engine
    a, = request(e, scope: "user:alice")
    b, = request(e, scope: "user:bob")
    c, = request(e, method: "PATCH", scope: "user:alice")
    d, = request(e, path: "/orders/2", scope: "user:alice")
    expect([a, b, c, d].map(&:action)).to all(eq(:proceed))
    expect(a.ticket.store_key).to eq(idempotency.store_key("user:alice", "POST", "/orders", key))
  end

  it "FR-12: a 5xx, a 408, a 425 and a 429 release the record" do
    e = engine
    [500, 503, 408, 425, 429].each do |status|
      first, = request(e, path: "/orders/#{status}")
      e.finish(first.ticket, saved(status))
      expect(request(e, path: "/orders/#{status}").first.action).to eq(:proceed), "a retry after #{status}"
    end
    expect(events.map(&:type).tally).to eq("claimed" => 10, "released" => 5)
  end

  it "FR-12: saveServerErrors saves a 500, but a 429 still releases" do
    e = engine(save_server_errors: true)
    first, = request(e)
    e.finish(first.ticket, saved(500))
    expect(request(e).first.response.status).to eq(500)
    other, = request(e, path: "/other")
    e.finish(other.ticket, saved(429))
    expect(request(e, path: "/other").first.action).to eq(:proceed)
  end

  it "FR-12: abort releases the record after an exception" do
    e = engine
    first, = request(e)
    e.abort(first.ticket)
    expect(request(e).first.action).to eq(:proceed)
    expect(events.map(&:type)).to eq(%w[claimed released claimed])
  end

  it "protocol FR-5: a 4xx of the handler is saved" do
    e = engine
    first, = request(e)
    e.finish(first.ticket, saved(404))
    expect(request(e).first.response.status).to eq(404)
  end

  it "NFR-2: a record keeps the allowed headers and save_headers, and never Set-Cookie" do
    e = engine(save_headers: %w[X-Saved Set-Cookie])
    first, = request(e)
    headers = [%w[Content-Type application/json], %w[Set-Cookie a=1], %w[X-Saved 1], %w[X-Other 1], ["ETag", '"1"']]
    e.finish(first.ticket, saved(201, headers))
    expect(request(e).first.response.headers).to eq(
      [%w[content-type application/json], %w[x-saved 1], ["etag", '"1"'], %w[idempotent-replayed true]]
    )
  end

  it "a response over max_response_bytes is saved with an empty body" do
    e = engine(max_response_bytes: 4)
    first, = request(e)
    e.finish(first.ticket, saved(201, [%w[Location /orders/41]], "12345"))
    replay = request(e).first.response
    expect([replay.status, replay.body]).to eq([201, ""])
    expect(replay.headers.first).to eq(%w[location /orders/41])
  end

  it "a body over max_body_bytes passes and reports too-large, by its length or by its bytes" do
    by_length, reads = request(engine(max_body_bytes: 10), content_length: 11)
    expect([by_length.action, by_length.reason, reads]).to eq([:pass, :too_large, 0])
    by_bytes, reads = request(engine(max_body_bytes: 10))
    expect([by_bytes.action, by_bytes.reason, reads]).to eq([:pass, :too_large, 1])
    expect(events.map(&:type)).to eq(%w[too-large too-large])
    expect(events.first.store_key).to be_nil
  end

  it "two multipart bodies with other boundaries are the same request" do
    multipart = lambda do |boundary|
      "--#{boundary}\r\nContent-Disposition: form-data; name=\"qty\"\r\n\r\n1\r\n--#{boundary}--\r\n"
    end
    e = engine
    first, = request(e, content_type: "multipart/form-data; boundary=AAAA", body: multipart.call("AAAA"))
    e.finish(first.ticket, saved)
    retry_result, = request(e, content_type: "multipart/form-data; boundary=BBBB", body: multipart.call("BBBB"))
    expect(retry_result.response.headers.last).to eq(%w[idempotent-replayed true])
  end

  it "protocol FR-9: the anonymous scope on a required route is reported one time" do
    e = engine(required: ["/payments", "/refunds"])
    request(e, path: "/payments")
    request(e, path: "/refunds")
    expect(events.count { |event| event.type == "anonymous-scope" }).to eq(1)
  end

  it "an optional route with the anonymous scope, or a required route with a user, reports nothing" do
    request(engine)
    request(engine(required: true), scope: "user:42")
    expect(events.map(&:type)).not_to include("anonymous-scope")
  end

  it "each event has the method, the path, a hashed store key and a duration" do
    request(engine, method: "post")
    event = events.first
    expect([event.request_method, event.path]).to eq(%w[POST /orders])
    expect(event.store_key).to match(/\A\h{64}\z/)
    expect(event.duration).to be >= 0
  end

  it "the default on_event warns for too-large and anonymous-scope only" do
    e = described_class.new(store: store, required: true, max_body_bytes: 100)
    anonymous = %r{\[idempotency\] POST /orders: a required route has the anonymous scope}
    expect { request(e) }.to output(anonymous).to_stderr
    expect { request(e, body: "x" * 101) }.to output(/over max_body_bytes/).to_stderr
    expect { request(e, path: "/other", scope: "user:1") }.not_to output.to_stderr
  end

  it "needs a store" do
    expect { described_class.new(store: nil) }.to raise_error(ArgumentError, /store/)
  end
end
