# frozen_string_literal: true

# Compares the Ruby, Rails and Rack of a lane with protocol/support.json. CI runs it after it
# installs the gems of the lane, so a lockfile that support.json does not match stops the job:
#
#   BUNDLE_GEMFILE=gemfiles/newest.gemfile bundle exec ruby gemfiles/check_lane.rb newest

require "json"
require "rack"
require "rails"

lane = ARGV.fetch(0) { abort "Usage: bundle exec ruby gemfiles/check_lane.rb newest|previous" }
support = JSON.parse(File.read(File.expand_path("../../../protocol/support.json", __dir__)))
wanted = support.dig("languages", "ruby", "lanes", lane) or abort "protocol/support.json has no Ruby lane #{lane}"
actual = { "ruby" => RUBY_VERSION, "rails" => Rails.version, "rack" => Rack.release }

wrong = actual.reject { |name, version| version == wanted.fetch(name) || version.start_with?("#{wanted.fetch(name)}.") }
wrong.each do |name, version|
  warn "#{lane}: #{name} is #{version}, but protocol/support.json gives #{wanted.fetch(name)}"
end
abort "Use the Ruby of the lane. Update gemfiles/#{lane}.gemfile and its lockfile (see CI.md)." unless wrong.empty?

puts "#{lane}: Ruby #{actual['ruby']}, Rails #{actual['rails']}, Rack #{actual['rack']}"
