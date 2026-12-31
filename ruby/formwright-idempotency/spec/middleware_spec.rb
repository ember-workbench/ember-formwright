# frozen_string_literal: true

require "spec_helper"
require "logger"
require "rack/lint"
require "rack/mock"
require "stringio"
require "tempfile"

# The Rack middleware, against the requirements FR-6 to FR-13 and NFR-2 of the plan. Rack::Lint
# checks each request and each response, in front of the middleware and of the handler.
RSpec.describe Formwright::Idempotency::Middleware do
  idempotency = Formwright::Idempotency
  # CI runs these specs on Rack 3 and on Rack 2 (protocol/support.json). Rack 2 has no streaming
  # body, and it joins the values of a repeated header with "\n" in place of an Array.
  rack2 = Gem::Version.new(Rack.release) < Gem::Version.new("3")

  let(:key) { "8e03978e-40d5-43e8-bc93-6894a57f9324" }
  let(:order) { '{"sku":"TBL-OAK-180","qty":1}' }
  let(:clock) { FakeClock.new }
  let(:store) { idempotency::MemoryStore.new(now: clock) }
  let(:events) { [] }
  let(:calls) { [] }
  let(:options) { {} }
  let(:respond) { ->(_env, count) { [201, json_headers(count), [JSON.generate(id: 40 + count)]] } }

  let(:handler) do
    lambda do |env|
      body = env["rack.input"].read
      calls << body
      respond.call(env, calls.size)
    end
  end

  # The handler behind the middleware.
  let(:inner) { Rack::Lint.new(handler) }

  let(:app) do
    settings = { store: store, on_event: ->(event) { events << event } }.merge(options)
    Rack::Lint.new(described_class.new(inner, **settings))
  end

  def json_headers(count)
    { "content-type" => "application/json", "location" => "/orders/#{40 + count}", "etag" => %("#{count}"),
      "set-cookie" => "session=#{count}", "x-request-id" => count.to_s }
  end

  def post(path = "/orders", body: order, header: %("#{key}"), method: "POST", env: {})
    request_env = { method: method, input: body, "CONTENT_TYPE" => "application/json" }
    request_env["HTTP_IDEMPOTENCY_KEY"] = header if header
    Rack::MockRequest.new(app).request(method, path, request_env.merge(env))
  end

  # The headers of a POST as the middleware gives them, with no Rack::MockResponse. The
  # MockResponse of Rack 2 adds a Content-Length header.
  def response_headers
    env = Rack::MockRequest.env_for("/orders", method: "POST", input: order, "CONTENT_TYPE" => "application/json",
                                               "HTTP_IDEMPOTENCY_KEY" => %("#{key}"))
    _status, headers, body = app.call(env)
    body.each { |_chunk| nil }
    body.close
    headers
  end

  def replayed(response) = response.headers["idempotent-replayed"]

  it "FR-6: a new key runs the handler one time, with no replay header" do
    response = post
    expect([response.status, replayed(response)]).to eq([201, nil])
    expect(calls).to eq([order])
  end

  it "FR-7: a retry gets the saved response, and the handler does not run" do
    first = post
    retry_response = post
    expect(replayed(retry_response)).to eq("true")
    expect([retry_response.status, retry_response.body]).to eq([201, first.body])
    expect(retry_response.headers["location"]).to eq("/orders/41")
    expect(calls.size).to eq(1)
  end

  it "FR-8: a retry during the first request gets 409 with Retry-After" do
    started = Thread::Queue.new
    finish = Thread::Queue.new
    options[:on_event] = ->(event) { started << :go if event.type == "claimed" }
    allow(handler).to receive(:call).and_wrap_original do |original, env|
      finish.pop
      original.call(env)
    end
    first = Thread.new { post }
    started.pop
    conflict = post
    finish << :go
    expect(first.value.status).to eq(201)
    expect(conflict.status).to eq(409)
    expect(conflict.headers["retry-after"]).to eq("1")
    expect(JSON.parse(conflict.body)).to eq(idempotency::PROBLEMS.fetch("in-progress"))
  end

  it "FR-9: a key with another body gets 422, and the handler does not run" do
    post
    response = post(body: '{"sku":"TBL-OAK-180","qty":2}')
    expect(response.status).to eq(422)
    expect(response.headers["content-type"]).to eq("application/problem+json")
    expect(response.headers["content-language"]).to eq("en")
    expect(JSON.parse(response.body)).to eq(idempotency::PROBLEMS.fetch("key-reused"))
    expect(calls.size).to eq(1)
  end

  describe "FR-10" do
    it "a required path refuses a request with no key" do
      options[:required] = ["/orders"]
      response = post(header: nil)
      expect(JSON.parse(response.body)).to eq(idempotency::PROBLEMS.fetch("missing-key"))
      expect(calls).to be_empty
    end

    it "required true covers each path" do
      options[:required] = true
      expect(post("/anything", header: nil).status).to eq(400)
    end

    it "each path refuses a key out of the format" do
      response = post(header: '"abc"')
      expect(JSON.parse(response.body)).to eq(idempotency::PROBLEMS.fetch("invalid-key"))
      expect(calls).to be_empty
    end

    it "a path that is not required runs each request with no key" do
      post(header: nil)
      post(header: nil)
      expect(calls.size).to eq(2)
    end
  end

  it "a method out of the list runs with no protection, and the methods option adds one" do
    post(method: "PUT")
    expect(replayed(post(method: "PUT"))).to be_nil
    expect(calls.size).to eq(2)
  end

  it "the methods option protects PUT" do
    options[:methods] = %w[POST PUT]
    post(method: "PUT")
    expect(replayed(post(method: "PUT"))).to eq("true")
  end

  describe "FR-11" do
    it "the scope hook gets the Rack request, and keys the record to its principal" do
      options[:scope] = ->(request) { request.get_header("HTTP_X_USER") }
      post(env: { "HTTP_X_USER" => "alice" })
      post(env: { "HTTP_X_USER" => "bob" })
      expect(replayed(post(env: { "HTTP_X_USER" => "alice" }))).to eq("true")
      expect(calls.size).to eq(2)
    end

    it "the default scope is the id of the Warden user" do
      # Warden puts an object in env["warden"], which Rack::Lint refuses, so this app has no Lint.
      middleware = described_class.new(handler, store: store, on_event: ->(event) { events << event })
      warden = Struct.new(:user)
      user = Struct.new(:id)
      send = lambda do |id|
        Rack::MockRequest.new(middleware).post("/orders", input: order, "HTTP_IDEMPOTENCY_KEY" => key,
                                                          "warden" => warden.new(user.new(id)))
      end
      send.call(7)
      send.call(8)
      expect(replayed(send.call(7))).to eq("true")
      expect(events.find { |event| event.type == "claimed" }.store_key)
        .to eq(idempotency.store_key("user:7", "POST", "/orders", key))
    end

    it "with no user, the Authorization header is the scope, else anonymous" do
      post(env: { "HTTP_AUTHORIZATION" => "Bearer a" })
      post(env: { "HTTP_AUTHORIZATION" => "Bearer b" })
      post
      expect(replayed(post(env: { "HTTP_AUTHORIZATION" => "Bearer a" }))).to eq("true")
      expect(calls.size).to eq(3)
    end

    it "a key is scoped to the method and the path, and the path keeps its percent-encoding" do
      options[:methods] = %w[POST PATCH]
      post
      post(method: "PATCH")
      post("/orders/caf%C3%A9")
      expect(replayed(post("/orders/caf%C3%A9"))).to eq("true")
      expect(events.map(&:path)).to include("/orders/caf%C3%A9")
      expect(calls.size).to eq(3)
    end
  end

  describe "FR-12" do
    it "a 500, a 408, a 425 and a 429 release the key" do
      statuses = [500, 408, 425, 429]
      allow(respond).to receive(:call) { |_env, count| [statuses[count - 1] || 201, {}, []] }
      statuses.each { |status| expect(post.status).to eq(status) }
      expect(post.status).to eq(201)
      expect(calls.size).to eq(5)
    end

    it "an exception releases the key and goes on to the server" do
      allow(respond).to receive(:call).and_raise(RuntimeError, "boom")
      expect { post }.to raise_error(RuntimeError, "boom")
      allow(respond).to receive(:call).and_call_original
      expect(post.status).to eq(201)
      expect(events.map(&:type)).to eq(%w[claimed released claimed saved])
    end

    it "save_server_errors saves a 500" do
      options[:save_server_errors] = true
      allow(respond).to receive(:call).and_return([500, { "content-type" => "text/plain" }, ["down"]])
      post
      retry_response = post
      expect([retry_response.status, retry_response.body, replayed(retry_response)]).to eq([500, "down", "true"])
    end
  end

  it "a 4xx of the handler is saved" do
    allow(respond).to receive(:call).and_return([404, {}, ["missing"]])
    post
    expect([post.status, calls.size]).to eq([404, 1])
  end

  describe "FR-13" do
    it "a record expires after the ttl" do
      options[:ttl] = 2
      post
      clock.advance(2.001)
      expect(replayed(post)).to be_nil
      expect(calls.size).to eq(2)
    end

    it "a lock expires after the lock timeout" do
      options[:lock_timeout] = 2
      during = []
      allow(respond).to receive(:call).and_wrap_original do |original, env, count|
        if count == 1
          # The first request is still in the handler, so its lock is in the store.
          [2, 0.001].each do |seconds|
            clock.advance(seconds)
            during << post
          end
        end
        original.call(env, count)
      end
      expect(post.status).to eq(201)
      expect(during.map(&:status)).to eq([409, 201])
      expect(replayed(during.last)).to be_nil
      expect(calls.size).to eq(2)
    end
  end

  describe "NFR-2" do
    it "a replay has the allowed headers, and never Set-Cookie or Content-Length" do
      allow(respond).to receive(:call).and_wrap_original do |original, *arguments|
        status, headers, body = original.call(*arguments)
        [status, headers.merge("content-length" => body.sum(&:bytesize).to_s), body]
      end
      first = post
      headers = response_headers
      expect(headers["idempotent-replayed"]).to eq("true")
      %w[content-type location etag].each { |name| expect(headers[name]).to eq(first.headers[name]) }
      %w[set-cookie x-request-id content-length].each { |name| expect(headers).not_to have_key(name) }
    end

    it "save_headers keeps more headers" do
      options[:save_headers] = ["X-Request-Id"]
      post
      expect(post.headers["x-request-id"]).to eq("1")
    end

    it "a repeated header keeps each value" do
      link = rack2 ? "</a>; rel=a\n</b>; rel=b" : ["</a>; rel=a", "</b>; rel=b"]
      allow(respond).to receive(:call).and_return([201, { "link" => link }, ["ok"]])
      post
      retry_response = post
      expect([retry_response.headers["link"], replayed(retry_response)]).to eq([link, "true"])
    end
  end

  it "a response over max_response_bytes replays its status and headers with an empty body" do
    options[:max_response_bytes] = 4
    post
    retry_response = post
    expect([retry_response.status, retry_response.body, retry_response.headers["location"]]).to eq([201, "", "/orders/41"])
  end

  describe "the request body" do
    it "the handler gets the body that the middleware hashed" do
      post(body: '{"qty":3}')
      expect(calls).to eq(['{"qty":3}'])
    end

    it "a body over max_body_bytes by its length passes, reports too-large, and is not read" do
      options[:max_body_bytes] = 10
      post
      post
      expect(calls).to eq([order, order])
      expect(events.map(&:type)).to eq(%w[too-large too-large])
    end

    it "a body over max_body_bytes with no length still reaches the handler whole" do
      options[:max_body_bytes] = 10
      env = Rack::MockRequest.env_for("/orders", method: "POST", input: order, "CONTENT_TYPE" => "application/json",
                                                 "HTTP_IDEMPOTENCY_KEY" => key)
      env.delete("CONTENT_LENGTH")
      status, = app.call(env)
      expect(status).to eq(201)
      expect(calls).to eq([order])
      expect(events.map(&:type)).to eq(["too-large"])
    end

    it "an input that cannot rewind, over max_body_bytes, still reaches the handler whole" do
      forward_only = Class.new do
        def initialize(text)
          @io = StringIO.new(text)
        end

        def read(*args)
          @io.read(*args)
        end
      end
      middleware = described_class.new(handler, store: store, max_body_bytes: 10,
                                                on_event: ->(event) { events << event })
      env = Rack::MockRequest.env_for("/orders", method: "POST", "CONTENT_TYPE" => "application/json",
                                                 "HTTP_IDEMPOTENCY_KEY" => key)
      env.delete("CONTENT_LENGTH")
      env["rack.input"] = forward_only.new(order)
      status, = middleware.call(env)
      expect([status, calls, events.map(&:type)]).to eq([201, [order], ["too-large"]])
    end

    it "a request with no rack.input has an empty body" do
      middleware = described_class.new(->(_env) { [201, {}, ["ok"]] }, store: store,
                                                                         on_event: ->(event) { events << event })
      env = Rack::MockRequest.env_for("/orders", method: "POST", "HTTP_IDEMPOTENCY_KEY" => key)
      env.delete("rack.input")
      status, = middleware.call(env)
      expect([status, events.map(&:type)]).to eq([201, %w[claimed saved]])
    end

    it "an input that reads UTF-8 text gives the handler the same bytes as a binary string" do
      utf8_input = Class.new(StringIO) do
        def read(...) = super&.force_encoding(Encoding::UTF_8)
      end
      body = '{"note":"Eiche – 180 cm"}'
      middleware = described_class.new(handler, store: store, on_event: ->(event) { events << event })
      send = lambda do
        env = Rack::MockRequest.env_for("/orders", method: "POST", "CONTENT_TYPE" => "application/json",
                                                   "HTTP_IDEMPOTENCY_KEY" => key)
        env["rack.input"] = utf8_input.new(body.b)
        env["CONTENT_LENGTH"] = body.bytesize.to_s
        middleware.call(env)
      end
      send.call
      _, headers, = send.call
      expect(calls).to eq([body.b])
      expect(calls.first.encoding).to eq(Encoding::BINARY)
      expect(headers["idempotent-replayed"]).to eq("true")
    end

    it "two multipart requests with other boundaries are the same request, and the handler parses each part" do
      parsed = []
      allow(handler).to receive(:call).and_wrap_original do |original, env|
        parsed << Rack::Request.new(env).POST.slice("sku", "qty")
        original.call(env)
      end
      multipart = lambda do |boundary|
        body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"sku\"\r\n\r\nTBL-OAK-180\r\n" \
               "--#{boundary}\r\nContent-Disposition: form-data; name=\"qty\"\r\n\r\n1\r\n--#{boundary}--\r\n"
        post(body: body, env: { "CONTENT_TYPE" => "multipart/form-data; boundary=#{boundary}" })
      end
      multipart.call("AaB03x")
      expect(replayed(multipart.call("ZzY98w"))).to eq("true")
      expect(parsed).to eq([{ "sku" => "TBL-OAK-180", "qty" => "1" }])
    end
  end

  describe "the response body" do
    it "an each-only body is saved when the server closes it" do
      allow(respond).to receive(:call) { [201, {}, EachOnly.new(%w[one two])] }
      first = post
      expect([first.body, replayed(post), post.body]).to eq(%w[onetwo true onetwo])
    end

    it "an each-only body that raises releases the key" do
      allow(respond).to receive(:call) { [201, {}, EachOnly.new(Enumerator.new { |_out| raise "lost" })] }
      expect { post }.to raise_error(RuntimeError, "lost")
      expect(events.map(&:type)).to eq(%w[claimed released])
    end

    it "an each-only body over max_response_bytes, by its length, is saved with an empty body and not read" do
      options[:max_response_bytes] = 4
      allow(respond).to receive(:call) { [201, { "content-length" => "6" }, EachOnly.new(%w[abc def].each)] }
      expect(post.body).to eq("abcdef")
      retry_response = post
      expect([retry_response.body, replayed(retry_response)]).to eq(["", "true"])
    end

    it "a file body is saved from its path" do
      file = Tempfile.new("body")
      file.write("from a file")
      file.flush
      allow(respond).to receive(:call) { [201, {}, FileBody.new(file.path)] }
      expect(post.body).to eq("from a file")
      expect(post.body).to eq("from a file")
      expect(calls.size).to eq(1)
    ensure
      file&.close!
    end

    it "an each-only body over max_response_bytes, by its bytes, is saved with an empty body" do
      options[:max_response_bytes] = 4
      allow(respond).to receive(:call) { [201, {}, EachOnly.new(%w[abc def])] }
      expect(post.body).to eq("abcdef")
      retry_response = post
      expect([retry_response.body, replayed(retry_response)]).to eq(["", "true"])
    end

    it "a file body over max_response_bytes is saved with an empty body" do
      options[:max_response_bytes] = 4
      file = Tempfile.new("body")
      file.write("from a file")
      file.flush
      allow(respond).to receive(:call) { [201, {}, FileBody.new(file.path)] }
      expect(post.body).to eq("from a file")
      retry_response = post
      expect([retry_response.body, replayed(retry_response)]).to eq(["", "true"])
    ensure
      file&.close!
    end

    context "with a streaming body (call and no each)" do
      # Rack 2 has no streaming body. Its Lint gives each body an each method, so on Rack 2 the
      # handler here has no Lint.
      let(:inner) { rack2 ? handler : Rack::Lint.new(handler) }

      it "saves the record with an empty body" do
        allow(respond).to receive(:call) { [201, {}, ->(stream) { stream.write("live") && stream.close }] }
        app.call(Rack::MockRequest.env_for("/orders", method: "POST", input: order, "HTTP_IDEMPOTENCY_KEY" => key))
        retry_response = post
        expect([retry_response.status, retry_response.body, replayed(retry_response)]).to eq([201, "", "true"])
      end
    end
  end

  describe "the events" do
    it "a logger gets one debug line for each event, and a warning for too-large" do
      output = StringIO.new
      logger = Logger.new(output, level: :debug)
      middleware = described_class.new(handler, store: store, logger: logger, max_body_bytes: 40)
      Rack::MockRequest.new(middleware).post("/orders", input: order, "HTTP_IDEMPOTENCY_KEY" => key)
      Rack::MockRequest.new(middleware).post("/orders", input: "x" * 41, "HTTP_IDEMPOTENCY_KEY" => key)
      lines = output.string.lines
      expect(lines.grep(/DEBUG -- : \[idempotency\] claimed POST \/orders \h{64} \(\d+\.\d\d ms\)/).size).to eq(1)
      expect(lines.grep(/DEBUG -- : \[idempotency\] saved POST \/orders/).size).to eq(1)
      expect(lines.grep(/WARN -- : \[idempotency\] POST \/orders: the body is over max_body_bytes/).size).to eq(1)
    end

    it "with no logger and no on_event, it warns about the anonymous scope on a required path" do
      middleware = described_class.new(handler, store: store, required: true)
      expect { Rack::MockRequest.new(middleware).post("/orders", input: order, "HTTP_IDEMPOTENCY_KEY" => key) }
        .to output(/a required route has the anonymous scope/).to_stderr
    end
  end

  it "the env tells the app why a request had no protection, and gives the engine" do
    seen = []
    allow(respond).to receive(:call) do |env, _count|
      seen << [env[described_class::PASS_REASON], env[described_class::ENGINE].class]
      [201, {}, []]
    end
    post(header: nil)
    post(method: "PUT")
    expect(seen).to eq([[:missing_key, idempotency::Engine], [:method, idempotency::Engine]])
  end

  it "a second middleware in the same stack lets the first one do the work" do
    inner = described_class.new(handler, store: idempotency::MemoryStore.new, on_event: ->(event) { events << event })
    outer = described_class.new(inner, store: store, on_event: ->(event) { events << event })
    request = -> { Rack::MockRequest.new(outer).post("/orders", input: order, "HTTP_IDEMPOTENCY_KEY" => key) }
    expect(request.call.status).to eq(201)
    expect(request.call.headers["idempotent-replayed"]).to eq("true")
    expect(events.map(&:type)).to eq(%w[claimed saved replayed])
  end

  it "needs a store" do
    expect { described_class.new(handler, store: nil) }.to raise_error(ArgumentError, /store/)
  end
end

# A body with each and close only.
class EachOnly
  def initialize(chunks)
    @chunks = chunks
  end

  def each(&) = @chunks.each(&)
  def close = nil
end

# A body with a path, as Rack::Files gives one.
class FileBody
  attr_reader :to_path

  def initialize(path)
    @to_path = path
  end

  def each
    yield File.binread(@to_path)
  end
end
