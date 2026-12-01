# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../ios-internal-alpha'

class IOSInternalAlphaTest < Minitest::Test
  SOURCE = 'a' * 40
  APP = '6810300888'
  BUNDLE = 'com.justspeaktoit.ios.alpha'
  TEAM = 'TESTTEAM01'
  GROUP = 'internal-group'
  TESTER = 'owner'

  class ReadOnlyApple
    attr_accessor :groups, :builds, :uploads, :assigned, :testers, :state, :bundle

    def get(path)
      case path
      when "/v1/apps/#{APP}" then {'data' => {'attributes' => {'bundleId' => bundle}}}
      when '/v1/builds/build-id/buildBetaDetail' then {'data' => {'attributes' => {'internalBuildState' => state}}}
      else raise "Unexpected GET #{path}"
      end
    end

    def list(path)
      case path
      when "/v1/apps/#{APP}/betaGroups?limit=200" then groups
      when "/v1/betaGroups/#{GROUP}/betaTesters?limit=200" then testers
      when %r{\A/v1/builds\?} then builds
      when %r{\A/v1/apps/#{APP}/buildUploads\?} then uploads
      when '/v1/builds/build-id/betaGroups?limit=200' then assigned
      else raise "Unexpected list #{path}"
      end
    end
  end

  def setup
    @run = {'head_sha' => SOURCE, 'head_repository' => {'full_name' => IOSInternalAlpha::REPOSITORY},
      'path' => '.github/workflows/ci.yml', 'event' => 'workflow_dispatch', 'head_branch' => 'feat/duo',
      'status' => 'completed', 'conclusion' => 'success'}
    rows = IOSInternalAlpha::REQUIRED_JOBS.map { |name| {'name' => name, 'status' => 'completed', 'conclusion' => 'success'} }
    @jobs = {'jobs' => rows, 'total_count' => rows.length}
    @info = {'SpeakReleaseTrain' => 'alpha', 'CFBundleIdentifier' => BUNDLE, 'GitCommitSHA' => SOURCE,
      'DTSDKName' => 'iphoneos27.2', 'CFBundleSupportedPlatforms' => ['iPhoneOS'],
      'CFBundleShortVersionString' => '3.4.0', 'CFBundleVersion' => '1000.0.601'}
    @options = {'method' => 'app-store', 'signingStyle' => 'manual', 'signingCertificate' => 'Apple Distribution',
      'teamID' => TEAM, 'provisioningProfiles' => {BUNDLE => '01234567-89ab-cdef-0123-456789abcdef'}}
    @signing = "TeamIdentifier=#{TEAM}\nAuthority=Apple Distribution: Test"
    @apple = ReadOnlyApple.new
    @apple.bundle = BUNDLE
    @apple.groups = [group(GROUP, true), group('public', false)]
    @apple.testers = [{'id' => TESTER}]
    @apple.builds = []
    @apple.uploads = []
    @apple.assigned = [{'id' => GROUP}]
    @apple.state = 'IN_BETA_TESTING'
  end

  def group(id, internal, automatic = false)
    {'id' => id, 'attributes' => {'isInternalGroup' => internal, 'hasAccessToAllBuilds' => automatic}}
  end

  def gate
    IOSInternalAlpha::AppleGate.new(client: @apple, app: APP, bundle: BUNDLE, group: GROUP,
      tester: TESTER, version: '3.4.0', build: '1000.0.601')
  end

  def check_archive(info = @info, signing = @signing)
    IOSInternalAlpha.check_archive!(info, SOURCE, BUNDLE, @options, signing)
  end

  def add_build(audience = 'INTERNAL_ONLY', state = 'VALID')
    @apple.builds = [{'id' => 'build-id', 'attributes' => {
      'buildAudienceType' => audience, 'processingState' => state, 'expired' => false}}]
  end

  def test_exact_non_main_full_ci
    IOSInternalAlpha.check_ci!(SOURCE, @run, @jobs)
    [{'head_sha' => 'b' * 40}, {'head_branch' => 'main'}, {'conclusion' => 'failure'},
      {'event' => 'pull_request'}, {'path' => '.github/workflows/other.yml'},
      {'head_repository' => {'full_name' => 'fork/repo'}}].each do |changes|
      assert_raises(RuntimeError) { IOSInternalAlpha.check_ci!(SOURCE, @run.merge(changes), @jobs) }
    end
    @jobs['jobs'].first['conclusion'] = 'skipped'
    assert_raises(RuntimeError) { IOSInternalAlpha.check_ci!(SOURCE, @run, @jobs) }
    assert_raises(RuntimeError) { IOSInternalAlpha.check_ci!(SOURCE, @run, @jobs.merge('total_count' => 200)) }
  end

  def test_export_is_internal_only_and_keeps_exact_build_number
    @options['testFlightInternalTestingOnly'] = false
    @options['manageAppVersionAndBuildNumber'] = true
    export = check_archive
    assert_equal 'upload', export['destination']
    assert_equal true, export['testFlightInternalTestingOnly']
    assert_equal false, export['manageAppVersionAndBuildNumber']
    assert_equal @options['provisioningProfiles'], export['provisioningProfiles']
    assert_equal false, @options['testFlightInternalTestingOnly']
  end

  def test_archive_fails_closed_for_wrong_sdk_identity_source_or_signing
    %w[27.0 26.2 unknown].each { |sdk| assert_raises(RuntimeError) { IOSInternalAlpha.check_sdk!(sdk) } }
    %w[27.1 27.2 28.0].each { |sdk| IOSInternalAlpha.check_sdk!(sdk) }
    [{'DTSDKName' => 'iphonesimulator27.2'}, {'DTSDKName' => 'iphoneos27.0'},
      {'GitCommitSHA' => 'development'}, {'SpeakReleaseTrain' => 'stable'},
      {'CFBundleIdentifier' => 'com.justspeaktoit.ios'}].each do |changes|
      assert_raises(RuntimeError) { check_archive(@info.merge(changes)) }
    end
    assert_raises(RuntimeError) { check_archive(@info, @signing.sub(TEAM, 'OTHERSIGN1')) }
    assert_raises(RuntimeError) { check_archive(@info, 'Signature=adhoc') }
  end

  def test_requires_explicit_internal_group_and_existing_tester
    gate.check_group!
    @apple.groups << group('another-internal', true, true)
    assert_raises(RuntimeError) { gate.check_group! }
    @apple.groups = [group(GROUP, false)]
    assert_raises(RuntimeError) { gate.check_group! }
    @apple.groups = [group(GROUP, true, nil)]
    assert_raises(RuntimeError) { gate.check_group! }
    @apple.groups = [group(GROUP, true)]
    @apple.testers = []
    assert_raises(RuntimeError) { gate.check_group! }
    @apple.bundle = 'com.justspeaktoit.ios'
    assert_raises(RuntimeError) { gate }
  end

  def test_allows_automatic_distribution_only_to_the_selected_sole_tester
    @apple.groups = [group(GROUP, true, true), group('another-internal', true), group('public', false, true)]
    gate.check_group!
    @apple.testers << {'id' => 'someone-else'}
    assert_raises(RuntimeError) { gate.check_group! }
  end

  def test_preflight_blocks_existing_builds_and_pending_uploads
    gate.check_unused!
    add_build
    assert_raises(RuntimeError) { gate.check_unused! }
    @apple.builds = []
    @apple.uploads = [{'id' => 'pending'}]
    assert_raises(RuntimeError) { gate.check_unused! }
  end

  def test_verifies_apple_audience_processing_and_only_the_intended_group
    add_build
    assert_equal 'INTERNAL_ONLY', gate.verify!.fetch(:buildAudienceType)
    @apple.assigned << {'id' => 'public'}
    assert_raises(RuntimeError) { gate.verify! }
    @apple.assigned = [{'id' => GROUP}]
    @apple.state = 'READY_FOR_BETA_TESTING'
    assert_raises(RuntimeError) { gate.verify! }
    @apple.state = 'IN_BETA_TESTING'
    add_build('APP_STORE_ELIGIBLE')
    assert_raises(RuntimeError) { gate.verify! }
    add_build('INTERNAL_ONLY', 'PROCESSING')
    assert_raises(RuntimeError) { gate.verify! }
  end
end
