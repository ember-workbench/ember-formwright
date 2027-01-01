# frozen_string_literal: true

require "spec_helper"
require "logger"
require "rails"
require "action_controller/railtie"
require "formwright/idempotency/railtie"
require "rack/test"
require "stringio"

# A Warden stand-in: it puts a proxy with the user of the X-Spec-User header in env["warden"].
class SpecWarden
  User = Struct.new(:id)
  Proxy = Struct.new(:user)

  def initialize(app)
    @app = app
  end

  def call(env)
    id = env["HTTP_X_SPEC_USER"]
    env["warden"] = Proxy.new(id && User.new(id))
    @app.call(env)
  end
end

# One Rails app for this file. It boots before the first example and goes away after the last,
# so the generator in the other specs sees no app.
module RailtieSpec
  LOG = StringIO.new
  STORE = Formwright::Idempotency::MemoryStore.new
  UPLOADS = [] # rubocop:disable Style/MutableConstant -- the controller adds each upload

  module_function

  def boot
    const_set(:Application, application_class)
    Application.initialize!
    const_set(:OrdersController, controller_class)
    draw_routes(Application.routes)
    Application
  end

  def application_class
    Class.new(Rails::Application) do
      config.root = Dir.mktmpdir("fw-idem-railtie")
      config.eager_load = false
      config.api_only = true
      config.hosts.clear
      config.secret_key_base = "railtie-spec"
      config.logger = Logger.new(LOG, level: :debug)
      config.action_dispatch.show_exceptions = :all
      config.middleware.use SpecWarden
      config.idempotency.store = STORE
      config.idempotency.required = ["/required"]
    end
  end

  def controller_class
    Class.new(ActionController::API) do
      idempotent only: :update

      def create
        render json: { id: 41, user: request.env["warden"].user&.id }, status: :created, location: "/orders/41"
      end

      def update = render(json: { id: params[:id].to_i })
      def boom = raise("boom")

      def upload
        file = params.require(:file)
        UPLOADS << [file.original_filename, file.read, params[:qty]]
        render json: { size: file.size }, status: :created
      end
    end
  end

  def draw_routes(routes)
    routes.draw do
      post "/orders" => "railtie_spec/orders#create"
      patch "/orders/:id" => "railtie_spec/orders#update"
      post "/required" => "railtie_spec/orders#create"
      post "/boom" => "railtie_spec/orders#boom"
      post "/uploads" => "railtie_spec/orders#upload"
    end
  end

  def shutdown
    Rails.application = nil
    Rails.app_class = nil
    FileUtils.remove_entry(Application.config.root.to_s)
  end
end

RSpec.describe Formwright::Idempotency::Railtie do
  include Rack::Test::Methods

  key = "8e03978e-40d5-43e8-bc93-6894a57f9324"

  before(:context) { @application = RailtieSpec.boot }
  after(:context) { RailtieSpec.shutdown }

  def app = @application

  # Each example has its own key, because the store lives as long as the app.
  let(:example_key) { SecureRandom.uuid }

  def post_with_key(path, body = '{"qty":1}', headers = {})
    defaults = { "CONTENT_TYPE" => "application/json", "HTTP_IDEMPOTENCY_KEY" => %("#{example_key}") }
    post path, body, defaults.merge(headers)
  end

  it "adds the middleware at the end of the stack, after the middleware that sets the user" do
    names = app.middleware.middlewares.map(&:klass)
    expect(names.last).to eq(Formwright::Idempotency::Middleware)
    expect(names.index(SpecWarden)).to be < names.index(Formwright::Idempotency::Middleware)
  end

  it "replays a retry of a controller action, with the saved headers" do
    post_with_key("/orders")
    expect(last_response.status).to eq(201)
    first = last_response.body
    post_with_key("/orders")
    expect([last_response.status, last_response.body]).to eq([201, first])
    expect(last_response.headers["idempotent-replayed"]).to eq("true")
    expect(last_response.headers["location"]).to eq("/orders/41")
    expect(last_response.headers["content-type"]).to eq("application/json; charset=utf-8")
  end

  it "takes the options of config.idempotency: required" do
    post "/required", '{"qty":1}', "CONTENT_TYPE" => "application/json"
    expect(last_response.status).to eq(400)
    expect(JSON.parse(last_response.body)).to eq(Formwright::Idempotency::PROBLEMS.fetch("missing-key"))
  end

  it "uses the id of the Warden user as the default scope" do
    post_with_key("/orders", '{"qty":2}', "HTTP_X_SPEC_USER" => "7")
    expect(JSON.parse(last_response.body)["user"]).to eq("7")
    post_with_key("/orders", '{"qty":2}', "HTTP_X_SPEC_USER" => "8")
    expect(last_response.headers["idempotent-replayed"]).to be_nil
    expect(JSON.parse(last_response.body)["user"]).to eq("8")
  end

  it "writes a debug line for each event to the Rails logger" do
    RailtieSpec::LOG.truncate(0)
    post_with_key("/orders", '{"qty":3}')
    post_with_key("/orders", '{"qty":3}')
    lines = RailtieSpec::LOG.string.lines.grep(/\[idempotency\]/)
    expect(lines.map { |line| line[/\[idempotency\] (\S+)/, 1] }).to eq(%w[claimed saved replayed])
    expect(lines).to all(start_with("D, "))
  end

  it "releases the record when the action raises, and Rails answers 500" do
    post_with_key("/boom")
    expect(last_response.status).to eq(500)
    post_with_key("/boom")
    expect(last_response.status).to eq(500)
    expect(last_response.headers["idempotent-replayed"]).to be_nil
  end

  it "idempotent only: refuses an action with no key, and passes it with a key" do
    patch "/orders/41", '{"qty":1}', "CONTENT_TYPE" => "application/json"
    expect(last_response.status).to eq(400)
    expect(last_response.headers["content-type"]).to eq("application/problem+json")
    expect(last_response.headers["content-language"]).to eq("en")
    expect(JSON.parse(last_response.body)).to eq(Formwright::Idempotency::PROBLEMS.fetch("missing-key"))
    patch "/orders/41", '{"qty":1}', "CONTENT_TYPE" => "application/json", "HTTP_IDEMPOTENCY_KEY" => key
    expect(last_response.status).to eq(200)
  end

  it "an action with no idempotent mark runs with no key" do
    post "/orders", '{"qty":1}', "CONTENT_TYPE" => "application/json"
    expect(last_response.status).to eq(201)
  end

  it "FW-2: hashes the raw multipart body, and Rails still parses each part" do
    upload = lambda do
      file = Rack::Test::UploadedFile.new(StringIO.new("a file\x00\xff".b), "application/octet-stream",
                                          original_filename: "note.bin")
      post "/uploads", { "qty" => "1", "file" => file }, "HTTP_IDEMPOTENCY_KEY" => key
    end
    upload.call
    upload.call
    expect(last_response.headers["idempotent-replayed"]).to eq("true")
    expect(RailtieSpec::UPLOADS).to eq([["note.bin", "a file\x00\xff".b, "1"]])
  end

  describe ".middleware_arguments" do
    let(:settings) { ActiveSupport::OrderedOptions.new.merge!(Rails.application.config.idempotency) }
    let(:logger) { Logger.new(StringIO.new) }

    it "gives the options of the middleware" do
      arguments = described_class.middleware_arguments(settings, logger)
      expect(arguments).to include(store: RailtieSpec::STORE, required: ["/required"], methods: %w[POST PATCH],
                                   ttl: 86_400, lock_timeout: 60, save_server_errors: false,
                                   max_body_bytes: 10_485_760, max_response_bytes: 1_048_576, save_headers: [])
      expect(arguments.fetch(:on_event)).to respond_to(:call)
    end

    it "gives nothing and warns when the store is not set" do
      output = StringIO.new
      settings.store = nil
      expect(described_class.middleware_arguments(settings, Logger.new(output))).to be_nil
      expect(output.string).to include("config.idempotency.store is not set")
    end

    it "gives nothing and says nothing when the store is false" do
      output = StringIO.new
      settings.store = false
      expect(described_class.middleware_arguments(settings, Logger.new(output))).to be_nil
      expect(output.string).to be_empty
    end
  end
end
