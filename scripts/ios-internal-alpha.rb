#!/usr/bin/env ruby
# frozen_string_literal: true

require 'open3'
require_relative 'release-apple'

# Read-only Apple and GitHub preflight for a separately authorized internal upload.
module IOSInternalAlpha
  REPOSITORY = 'crmitchelmore/justspeaktoit'
  ROOT = File.expand_path('..', __dir__)
  REQUIRED_JOBS = ['CI Gate', 'iOS / Build iOS XCTest Products', 'iOS / Build iOS Library',
    'iOS / Build iOS Keyboard'].freeze
  UUID = /\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i

  def self.command(*arguments, input: '')
    output, error, status = Open3.capture3(*arguments, stdin_data: input, chdir: ROOT)
    raise "Could not verify #{arguments.first}" unless status.success?

    output + error
  end

  def self.plist(path)
    JSON.parse(command('/usr/bin/plutil', '-convert', 'json', '-o', '-', '--', path))
  end

  def self.check_sdk!(version)
    raise 'A device iOS SDK of 27.1 or later is required' unless
      version.match?(/\A\d+\.\d+(?:\.\d+)?\z/) && Gem::Version.new(version) >= Gem::Version.new('27.1')
  end

  def self.check_ci!(source, run, jobs)
    unless source.match?(/\A[0-9a-f]{40}\z/) && run['head_sha'] == source &&
           run.dig('head_repository', 'full_name') == REPOSITORY &&
           run['path'] == '.github/workflows/ci.yml' && run['event'] == 'workflow_dispatch' &&
           ![nil, '', 'main'].include?(run['head_branch']) &&
           run.values_at('status', 'conclusion') == %w[completed success]
      raise 'A successful non-main CI dispatch for the exact source commit is required'
    end

    rows = jobs.fetch('jobs')
    raise 'Incomplete CI job evidence' unless rows.length == jobs.fetch('total_count')
    REQUIRED_JOBS.each do |name|
      matching = rows.select { |job| job['name'] == name }
      unless matching.length == 1 && matching.first.values_at('status', 'conclusion') == %w[completed success]
        raise "Required CI job did not pass: #{name}"
      end
    end
  end

  def self.check_archive!(info, source, bundle, options, signing)
    unless info.values_at('SpeakReleaseTrain', 'CFBundleIdentifier', 'GitCommitSHA') == ['alpha', bundle, source]
      raise 'Archive identity or source differs from the approved iOS Alpha candidate'
    end
    sdk = /\Aiphoneos(\d+\.\d+(?:\.\d+)?)\z/.match(info.fetch('DTSDKName'))
    check_sdk!(sdk ? sdk[1] : '')
    unless info['CFBundleSupportedPlatforms'] == ['iPhoneOS'] &&
           info.fetch('CFBundleShortVersionString').match?(/\A\d+\.\d+(?:\.\d+)?\z/) &&
           info.fetch('CFBundleVersion').match?(/\A\d+(?:\.\d+){0,2}\z/)
      raise 'Archive must be a versioned iOS device build'
    end
    team = options.fetch('teamID')
    unless %w[app-store app-store-connect].include?(options['method']) &&
           options['signingStyle'] == 'manual' && options['signingCertificate'] == 'Apple Distribution' &&
           team.match?(/\A[A-Z0-9]{10}\z/) && signing.lines.map(&:strip).include?("TeamIdentifier=#{team}") &&
           signing.lines.any? { |line| line.start_with?('Authority=Apple Distribution:') } &&
           options.fetch('provisioningProfiles').fetch(bundle).match?(UUID)
      raise 'A signed archive with matching manual App Store distribution options is required'
    end
    options.slice('teamID', 'signingStyle', 'signingCertificate', 'provisioningProfiles', 'uploadSymbols').merge(
      'method' => 'app-store-connect', 'destination' => 'upload',
      'testFlightInternalTestingOnly' => true, 'manageAppVersionAndBuildNumber' => false)
  end

  class AppleGate
    def initialize(client:, app:, bundle:, group:, tester:, version:, build:)
      @client, @app, @group, @tester = client, app, group, tester
      @version, @build = version, build
      raise 'App Store Connect app is not the iOS Alpha app' unless
        client.get("/v1/apps/#{app}").dig('data', 'attributes', 'bundleId') == bundle
    end

    def check_group!
      groups = @client.list("/v1/apps/#{@app}/betaGroups?limit=200")
      chosen = groups.find { |group| group['id'] == @group }
      unless chosen && chosen.dig('attributes', 'isInternalGroup') == true
        raise 'The explicit group must already be internal on the iOS Alpha app'
      end
      testers = @client.list("/v1/betaGroups/#{@group}/betaTesters?limit=200").map { |tester| tester.fetch('id') }
      unless testers.include?(@tester)
        raise 'The intended tester must already belong to the explicit internal group'
      end
      unless groups.all? do |group|
        internal = group.dig('attributes', 'isInternalGroup')
        automatic = group.dig('attributes', 'hasAccessToAllBuilds')
        internal == false || (internal == true && (automatic == false ||
          (automatic == true && group['id'] == @group && testers == [@tester])))
      end
        raise 'Automatic distribution could reach another tester or group evidence is incomplete'
      end
    end

    def check_unused!
      unless matching_builds.empty?
        raise 'This version and build already exist in TestFlight; verify the existing build'
      end

      query = URI.encode_www_form('filter[cfBundleVersion]' => @build,
        'filter[cfBundleShortVersionString]' => @version, 'filter[platform]' => 'IOS', 'limit' => 50)
      unless @client.list("/v1/apps/#{@app}/buildUploads?#{query}").empty?
        raise 'This version and build already have an upload record; do not upload again'
      end
    end

    def verify!
      builds = matching_builds
      raise 'Exactly one matching processed iOS Alpha build is required' unless builds.length == 1

      build = builds.first
      attrs = build.fetch('attributes')
      unless attrs.values_at('buildAudienceType', 'processingState', 'expired') == ['INTERNAL_ONLY', 'VALID', false]
        raise 'Apple has not confirmed a valid, unexpired internal-only build'
      end
      id = build.fetch('id')
      groups = @client.list("/v1/builds/#{id}/betaGroups?limit=200")
      raise 'Build is not assigned solely to the intended group' unless groups.map { |group| group['id'] } == [@group]

      state = @client.get("/v1/builds/#{id}/buildBetaDetail").dig('data', 'attributes', 'internalBuildState')
      raise 'Apple does not yet report internal testing as active' unless state == 'IN_BETA_TESTING'

      {appleBuildID: id, version: @version, build: @build, processingState: 'VALID',
       buildAudienceType: 'INTERNAL_ONLY', internalBuildState: state, internalGroupID: @group}
    end

    private

    def matching_builds
      query = URI.encode_www_form('filter[app]' => @app, 'filter[version]' => @build,
        'filter[preReleaseVersion.version]' => @version, 'limit' => 20)
      @client.list("/v1/builds?#{query}")
    end
  end

  def self.check_ci_run!(source, run_id)
    raise 'Expected an exact CI run ID' unless run_id.match?(/\A[1-9]\d*\z/)

    api = "repos/#{REPOSITORY}/actions/runs/#{run_id}"
    run = JSON.parse(command('gh', 'api', api))
    attempt = Integer(run.fetch('run_attempt'))
    jobs = JSON.parse(command('gh', 'api', "#{api}/attempts/#{attempt}/jobs?per_page=100"))
    check_ci!(source, run, jobs)
    attempt
  end

  def self.run(action, source, run_id, archive, candidate_path, options_path, group, tester, output = nil)
    unless %w[prepare verify].include?(action) &&
           [group, tester].all? { |id| id.match?(UUID) } && (action == 'prepare') == !output.nil?
      raise 'Expected action, full source, CI run ID, archive, candidate JSON, signing plist, group ID, tester ID and prepare output'
    end
    attempt = check_ci_run!(source, run_id)
    check_sdk!(command('xcrun', '--sdk', 'iphoneos', '--show-sdk-version').strip)
    apps = Dir.glob(File.join(archive, 'Products', 'Applications', '*.app'))
    raise 'Expected one main app in an Xcode archive' unless apps.length == 1

    app = File.expand_path(apps.first)
    pipeline = JSON.parse(File.read(File.join(ROOT, 'Config', 'ReleasePipeline.json')))
    trains = JSON.parse(File.read(File.join(ROOT, 'Sources', 'SpeakCore', 'Resources', 'ReleaseTrains.json')))
    bundle = trains.fetch('alpha').fetch('iosBundleIdentifier')
    command('/usr/bin/codesign', '--verify', '--deep', '--strict', '-R=anchor apple generic', app)
    signing = command('/usr/bin/codesign', '-dv', '--verbose=4', app)
    info = plist(File.join(app, 'Info.plist'))
    options = check_archive!(info, source, bundle, plist(File.expand_path(options_path)), signing)
    command('python3', File.join(ROOT, 'scripts/verify-release-train-archive.py'),
      app, File.expand_path(candidate_path), 'ios')
    apple = AppleGate.new(client: AppleRelease::Client.new, app: pipeline.fetch('apple').fetch('alpha').fetch('ios'),
      bundle: bundle, group: group, tester: tester, version: info.fetch('CFBundleShortVersionString'),
      build: info.fetch('CFBundleVersion'))
    apple.check_group!
    if action == 'prepare'
      apple.check_unused!
      xml = command('/usr/bin/plutil', '-convert', 'xml1', '-o', '-', '--', '-', input: JSON.generate(options))
      File.open(output, File::WRONLY | File::CREAT | File::EXCL, 0o600) { |file| file.write(xml) }
    else
      puts JSON.pretty_generate(apple.verify!.merge(localArchiveSource: source, ciRun: run_id, ciAttempt: attempt))
    end
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    IOSInternalAlpha.run(*ARGV)
  rescue IOSProfileBootstrap::ApiError, JSON::ParserError
    abort 'Internal Alpha gate could not read App Store Connect'
  rescue ArgumentError, KeyError, RuntimeError, SystemCallError => e
    abort "Internal Alpha gate stopped: #{e.message}"
  end
end
