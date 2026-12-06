#!/usr/bin/env ruby
# frozen_string_literal: true

module IOSAlphaVersionFloor
  def self.components(value)
    unless value.is_a?(String) && /\A(?:0|[1-9]\d*)(?:\.(?:0|[1-9]\d*)){0,2}\z/.match?(value)
      raise 'Apple returned an unsupported marketing version'
    end

    value.split('.').map(&:to_i).fill(0, value.count('.') + 1...3)
  end

  def self.observe(client:, app:, bundle:, internal_pin: nil)
    actual = client.get("/v1/apps/#{app}").dig('data', 'attributes', 'bundleId')
    raise 'Alpha App Store Connect identity mismatch' unless actual == bundle

    if internal_pin
      AppleRelease::InternalAlphaAudience.new(client: client, app: app, pin: internal_pin).check!
    else
      groups = client.list("/v1/apps/#{app}/betaGroups?limit=200").select do |group|
        group.dig('attributes', 'name') == 'Public Alpha' && group.dig('attributes', 'isInternalGroup') == false
      end
      raise 'Expected exactly one existing Public Alpha group' unless groups.length == 1
    end

    versions = client.list("/v1/apps/#{app}/preReleaseVersions?limit=200")
    beta = versions.select { |item| item.dig('attributes', 'platform') == 'IOS' }
    raise 'Apple returned no existing iOS TestFlight versions' if beta.empty?

    store = client.list("/v1/apps/#{app}/appStoreVersions?limit=200")
    uploads = client.list("/v1/apps/#{app}/buildUploads?filter%5Bplatform%5D=IOS&limit=50")
    values = beta.map { |item| item.dig('attributes', 'version') } +
      store.select { |item| item.dig('attributes', 'platform') == 'IOS' }.map { |item| item.dig('attributes', 'versionString') } +
      uploads.map { |item| item.dig('attributes', 'cfBundleShortVersionString') }
    values.map { |value| components(value) }.max
  end

  def self.check!(version, floor, allow_same: false)
    raise 'Use a three-component iOS marketing version' unless version.count('.') == 2

    order = components(version) <=> floor
    return if order.positive? || (allow_same && order.zero?)

    requirement = allow_same ? 'meet or exceed' : 'exceed'
    raise "iOS Alpha version must #{requirement} Apple's observed #{floor.join('.')}"
  end
end

if $PROGRAM_NAME == __FILE__
  require File.expand_path('scripts/release-apple', Dir.pwd)
  app = JSON.parse(File.read('Config/ReleasePipeline.json')).fetch('apple').fetch('alpha').fetch('ios')
  bundle = JSON.parse(File.read('Sources/SpeakCore/Resources/ReleaseTrains.json')).fetch('alpha').fetch('iosBundleIdentifier')
  pin = ENV['INTERNAL_ALPHA_AUDIENCE_PIN']
  client = AppleRelease::Client.new
  if ARGV == ['--check-owner']
    pin = AppleRelease::InternalAlphaAudience.automatic_owner(client: client, app: app).last
    puts "Verified automatic owner audience: #{pin}"
    ARGV.clear
  end
  floor = IOSAlphaVersionFloor.observe(client: client, app: app, bundle: bundle,
    internal_pin: pin.to_s.empty? ? nil : pin)
  puts "Highest observed iOS Alpha marketing version: #{floor.join('.')}"
  puts "First higher patch: #{floor[0]}.#{floor[1]}.#{floor[2] + 1}"
  IOSAlphaVersionFloor.check!(ARGV.fetch(0), floor, allow_same: ARGV[1] == 'allow-same') unless ARGV.empty?
end
