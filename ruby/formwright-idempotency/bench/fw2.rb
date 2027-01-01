# frozen_string_literal: true

# FW-2 of the plan: one 10 MiB multipart/form-data POST through the middleware, with a key and
# with no key, on the Rails and the Rack conformance apps (Puma, MemoryStore, default profile).
#
#   bundle exec ruby bench/fw2.rb [requests]
#
# For each app and each mode, the script starts a new server, sends the requests one after the
# other, and reads the peak memory of the server (VmHWM in /proc, so Linux only). Each response
# must give the SHA-256 of the body that the client sent, so the handler got the raw body whole.

require "digest"
require "net/http"
require "securerandom"
require "tmpdir"

# The measurement: the apps over HTTP, or in this process.
module FW2
  ROOT = File.expand_path("..", __dir__)
  APPS = { "rails" => ["conformance/rails/config.ru", 4311], "rack" => ["conformance/rack/config.ru", 4312] }.freeze
  # The body is 10 MiB, the default max_body_bytes, so the middleware protects it.
  SIZE = 10 * 1024 * 1024

  # The body that each request of a run sends.
  Upload = Data.define(:boundary, :payload) do
    def content_type = "multipart/form-data; boundary=#{boundary}"
  end

  module_function

  def new_upload
    boundary = "fw2-#{SecureRandom.hex(16)}"
    Upload.new(boundary: boundary, payload: body(boundary))
  end

  def body(boundary)
    head = "--#{boundary}\r\nContent-Disposition: form-data; name=\"note\"\r\n\r\nFW-2\r\n" \
           "--#{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"upload.bin\"\r\n" \
           "Content-Type: application/octet-stream\r\n\r\n"
    tail = "\r\n--#{boundary}--\r\n"
    (head.b + Random.bytes(SIZE - head.bytesize - tail.bytesize) + tail.b).freeze
  end

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond)

  def start(config, port, log)
    env = { "FW_IDEM_PROFILE" => "default", "FW_IDEM_STORE" => "memory", "RAILS_ENV" => "production" }
    pid = Process.spawn(env, "bundle", "exec", "puma", "--bind", "tcp://127.0.0.1:#{port}", "--threads", "16:16",
                        "--environment", "production", config, chdir: ROOT, %i[out err] => log)
    deadline = now + 120_000
    loop do
      return pid if Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/_conformance/health")).code == "200"
    rescue SystemCallError, IOError
      raise "the server did not start:\n#{File.read(log)}" if now > deadline || Process.wait(pid, Process::WNOHANG)

      sleep 0.2
    end
  end

  def stop(pid)
    Process.kill("TERM", pid)
    Process.wait(pid)
  end

  # @return [Integer] VmHWM of the process, in KiB
  def peak_kib(pid)
    File.read("/proc/#{pid}/status")[/^VmHWM:\s+(\d+) kB/, 1].to_i
  end

  def run(app, with_key, requests)
    config, port = APPS.fetch(app)
    upload = new_upload
    sha = Digest::SHA256.hexdigest(upload.payload)
    pid = start(config, port, File.join(Dir.tmpdir, "fw2-#{app}-#{Process.pid}.log"))
    times = Net::HTTP.start("127.0.0.1", port, read_timeout: 60) do |http|
      Array.new(requests) do
        time, response = timed_post(http, upload, with_key)
        check(app, response, sha)
        time
      end
    end
    { times: times.sort, peak: peak_kib(pid) }
  ensure
    stop(pid) if pid
  end

  # @return [Array(Float, Net::HTTPResponse)] the time in ms and the response
  def timed_post(http, upload, with_key)
    request = Net::HTTP::Post.new("/c/fw2", "Content-Type" => upload.content_type)
    request["Idempotency-Key"] = %("#{SecureRandom.uuid}") if with_key
    request.body = upload.payload
    started = now
    response = http.request(request)
    [now - started, response]
  end

  def check(app, response, sha)
    raise "#{app}: #{response.code} #{response.body[0, 200]}" unless response.code == "201"
    raise "#{app}: the handler did not get the body whole" unless response.body.include?(%("bodySha256":"#{sha}"))
  end

  def over_http(requests)
    puts "Puma: #{SIZE} bytes of multipart/form-data, #{requests} requests for each mode, a new server for each mode"
    puts "app    key         p50 ms     max ms   peak RSS MiB"
    APPS.each_key do |app|
      plain, keyed = [false, true].map { |with_key| run(app, with_key, requests) }
      { "no" => plain, "yes" => keyed }.each { |key, result| puts http_row(app, key, result) }
      added = keyed[:times][requests / 2] - plain[:times][requests / 2]
      puts format("%<app>-6s added: %<time>.2f ms at p50, %<mib>.1f MiB of peak RSS",
                  app: app, time: added, mib: (keyed[:peak] - plain[:peak]) / 1024.0)
    end
  end

  def http_row(app, key, result)
    times = result[:times]
    format("%<app>-6s %<key>-7s %<p50>10.2f %<max>10.2f %<mib>14.1f",
           app: app, key: key, p50: times[times.size / 2], max: times.last, mib: result[:peak] / 1024.0)
  end

  # The same apps in this process, with no HTTP: the time of each request and the bytes that
  # Ruby allocates for it (GC off). The input is a Tempfile, as Puma gives for a big body.
  def in_process(requests)
    apps = load_apps
    upload = new_upload
    puts "In process: #{requests} requests for each mode, the median"
    puts "app    key         p50 ms    allocated MiB"
    apps.each do |name, app|
      plain, keyed = [false, true].map { |with_key| medians(app, upload, with_key, requests) }
      { "no" => plain, "yes" => keyed }.each do |key, (time, mib)|
        puts format("%<app>-6s %<key>-7s %<time>10.2f %<mib>16.1f", app: name, key: key, time: time, mib: mib)
      end
      puts format("%<app>-6s added: %<time>.2f ms at p50, %<mib>.1f MiB allocated",
                  app: name, time: keyed[0] - plain[0], mib: keyed[1] - plain[1])
    end
  end

  def load_apps
    ENV["FW_IDEM_PROFILE"] = "default"
    ENV["FW_IDEM_STORE"] = "memory"
    ENV["RAILS_ENV"] = "production"
    rack = ::Rack::Builder.parse_file(File.join(ROOT, APPS.fetch("rack")[0]))
    require File.join(ROOT, "conformance/rails/app")
    { "rails" => Rails.application, "rack" => rack.is_a?(Array) ? rack.first : rack }
  end

  # @return [Array(Float, Float)] the median time in ms and the median MiB allocated
  def medians(app, upload, with_key, requests)
    3.times { call(app, upload, with_key) }
    samples = Array.new(requests) { call(app, upload, with_key) }
    times, bytes = samples.transpose
    [times.sort[requests / 2], bytes.sort[requests / 2] / 1_048_576.0]
  end

  # @return [Array(Float, Integer)] the time in ms and the bytes allocated
  def call(app, upload, with_key)
    input = Tempfile.new("fw2", binmode: true)
    input.write(upload.payload)
    input.rewind
    env = request_env(upload, input, with_key)
    GC.start
    GC.disable
    before = GC.stat(:malloc_increase_bytes)
    started = now
    status = answer(app, env)
    result = [now - started, GC.stat(:malloc_increase_bytes) - before]
    raise "status #{status}" unless status == 201

    result
  ensure
    GC.enable
    input&.close!
  end

  def request_env(upload, input, with_key)
    env = ::Rack::MockRequest.env_for("/c/fw2", :method => "POST", "CONTENT_TYPE" => upload.content_type,
                                                "CONTENT_LENGTH" => upload.payload.bytesize.to_s)
    env["rack.input"] = input
    env["HTTP_IDEMPOTENCY_KEY"] = %("#{SecureRandom.uuid}") if with_key
    env
  end

  # Calls the app and reads its response, as a server does.
  #
  # @return [Integer] the status
  def answer(app, env)
    status, _headers, response = app.call(env)
    response.each { |_chunk| nil }
    response.close if response.respond_to?(:close)
    status
  end
end

if ARGV.fetch(0, "") == "--in-process"
  require "rack"
  require "rack/mock"
  require "tempfile"
  FW2.in_process(Integer(ARGV.fetch(1, "20")))
else
  FW2.over_http(Integer(ARGV.fetch(0, "20")))
end
