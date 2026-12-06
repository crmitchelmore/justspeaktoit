# frozen_string_literal: true
require 'minitest/autorun'
require_relative '../release-apple'

class InternalAlphaAudienceTest < Minitest::Test
  GROUP = '00000000-0000-4000-8000-000000000001'
  OWNER = '00000000-0000-4000-8000-000000000002'
  AUTO = '00000000-0000-4000-8000-000000000003'
  APP = '6810300888'

  # No HTTP transport or mutation methods. An unexpected endpoint fails the test.
  class Reader
    attr_reader :lists, :gets
    def initialize
      @lists, @gets = {}, {}
    end
    def list(path)
      @lists.fetch(path)
    end
    def get(path)
      @gets.fetch(path)
    end
  end

  def setup
    @client = Reader.new
    @pin = Digest::SHA256.hexdigest([GROUP, OWNER].join("\n"))
    @target = {'id'=>GROUP, 'attributes'=>{'name'=>'Owner', 'isInternalGroup'=>true, 'hasAccessToAllBuilds'=>false, 'publicLinkEnabled'=>false}}
    @auto = {'id'=>AUTO, 'attributes'=>{'name'=>'App Store Connect Users', 'isInternalGroup'=>true, 'hasAccessToAllBuilds'=>false}}
    @groups = [@target, @auto, {'id'=>'public', 'attributes'=>{'isInternalGroup'=>false, 'publicLinkEnabled'=>true}}]
    @client.lists["/v1/apps/#{APP}/betaGroups?limit=200"] = @groups
    @target_members = @client.lists["/v1/betaGroups/#{GROUP}/relationships/betaTesters?limit=200"] = [{'id'=>OWNER}]
    @auto_members = @client.lists["/v1/betaGroups/#{AUTO}/relationships/betaTesters?limit=200"] = []
    @individual = @client.lists['/v1/builds/build/relationships/individualTesters?limit=200'] = []
    @assigned = @client.lists['/v1/betaGroups?filter%5Bbuilds%5D=build&limit=200'] = []
    @detail = {'internalBuildState'=>'IN_BETA_TESTING'}
    @client.gets['/v1/builds/build/buildBetaDetail'] = {'data'=>{'attributes'=>@detail}}
    @build = {'id'=>'build', 'attributes'=>{'version'=>'1000.9.0', 'expired'=>false, 'buildAudienceType'=>'INTERNAL_ONLY', 'processingState'=>'VALID'}}
    @holder = {'firstName'=>'Christopher', 'lastName'=>'Mitchelmore', 'username'=>'owner@example.invalid', 'roles'=>['ACCOUNT_HOLDER']}
    @client.lists['/v1/users?filter%5Broles%5D=ACCOUNT_HOLDER&limit=50'] = [{'attributes'=>@holder}]
    @members = @client.lists["/v1/betaGroups/#{GROUP}/betaTesters?limit=200"] =
      [{'id'=>OWNER, 'attributes'=>{'email'=>'OWNER@example.invalid'}}]
    @client.lists["/v1/betaGroups/#{AUTO}/betaTesters?limit=200"] = []
    @audience = AppleRelease::InternalAlphaAudience.new(client: @client, app: APP, pin: @pin)
  end

  def configure_automatic_owner
    @groups.delete(@auto)
    @target['attributes'].merge!('name'=>'App Store Connect Users', 'hasAccessToAllBuilds'=>true)
    @client.gets["/v1/apps/#{APP}"] = {'data'=>{'attributes'=>{'bundleId'=>'com.justspeaktoit.ios.alpha'}}}
    @auto_pin = 'owner-auto.' + Digest::SHA256.hexdigest(['com.justspeaktoit.ios.alpha', APP, GROUP, OWNER].join("\n"))
  end

  def automatic
    AppleRelease::InternalAlphaAudience.new(client: @client, app: APP, pin: @auto_pin)
  end

  def test_automatic_owner_uses_exact_apple_identity_and_existing_assignment
    configure_automatic_owner
    assert_equal @auto_pin, AppleRelease::InternalAlphaAudience.automatic_owner(client: @client, app: APP).last
    automatic.check!
    refute automatic.check!(build: @build)
    @assigned << @target
    assert automatic.check!(build: @build)
    @individual << {'id'=>OWNER}
    assert_raises(RuntimeError) { automatic.check!(build: @build) }
    assert_raises(RuntimeError) { @audience.check! }
  end

  def test_automatic_owner_denies_changed_access_and_incomplete_identity
    configure_automatic_owner
    @groups << @auto
    assert_raises(RuntimeError) { automatic }
    @groups.delete(@auto)
    @members << {'id'=>AUTO, 'attributes'=>{'email'=>'other@example.invalid'}}
    assert_raises(RuntimeError) { automatic }
    @members.pop
    @members.first['attributes']['email'] = 'other@example.invalid'
    assert_raises(RuntimeError) { automatic }
    @members.first['attributes']['email'] = @holder['username']
    @members.first['id'] = AUTO
    assert_raises(RuntimeError) { automatic }
    @members.first['id'] = OWNER
    @holder['roles'] = []
    assert_raises(RuntimeError) { automatic }
    @holder['roles'] = ['ACCOUNT_HOLDER']
    @target['attributes']['hasAccessToAllBuilds'] = false
    assert_raises(RuntimeError) { automatic }
    @target['attributes']['hasAccessToAllBuilds'] = true
    @target['attributes']['publicLinkEnabled'] = true
    assert_raises(RuntimeError) { automatic }
    @target['attributes']['publicLinkEnabled'] = false
    @client.gets["/v1/apps/#{APP}"]['data']['attributes']['bundleId'] = 'different.app'
    assert_raises(RuntimeError) { automatic }
  end

  def test_automatic_owner_rechecks_assignment_and_members_on_readback
    configure_automatic_owner
    initial = automatic
    @assigned << @target << @auto
    assert_raises(RuntimeError) { initial.check!(build: @build) }
    @assigned.pop
    @target_members << {'id'=>AUTO}
    assert_raises(RuntimeError) { initial.check!(build: @build) }
    @target_members.pop
    @build['attributes']['buildAudienceType'] = 'APP_STORE_ELIGIBLE'
    assert_raises(RuntimeError) { initial.check!(build: @build) }
  end

  def test_manual_assignment_then_readback
    @audience.check!
    refute @audience.check!(build: @build)
    @assigned << @target
    assert @audience.check!(build: @build)
    @detail['internalBuildState'] = 'READY_FOR_BETA_TESTING'
    refute @audience.check!(build: @build)
  end

  def test_manual_pin_does_not_authorize_a_tester_with_a_different_identity
    @members.first['attributes']['email'] = 'different@example.invalid'
    assert_raises(RuntimeError) { AppleRelease::InternalAlphaAudience.new(client: @client, app: APP, pin: @pin) }
  end

  def test_target_and_identity_must_match
    assert_raises(RuntimeError) { AppleRelease::InternalAlphaAudience.new(client: @client, app: APP, pin: 'a'*64) }
    @target_members.replace([{'id'=>AUTO}])
    assert_raises(RuntimeError) { @audience.check! }
    @target_members << {'id'=>OWNER}
    assert_raises(RuntimeError) { @audience.check! }
    @groups.delete(@target)
    assert_raises(RuntimeError) { @audience.check! }
  end

  def test_no_automatic_delivery_even_to_the_owner
    @auto_members << {'id'=>OWNER}
    assert_raises(RuntimeError) { @audience.check! }
    @auto_members.clear
    @auto['attributes']['hasAccessToAllBuilds'] = true
    assert_raises(RuntimeError) { @audience.check! }
    @auto['attributes']['hasAccessToAllBuilds'] = false
    @target['attributes']['hasAccessToAllBuilds'] = true
    assert_raises(RuntimeError) { @audience.check! }
  end

  def test_incomplete_or_public_target_is_refused
    @target['attributes']['publicLinkEnabled'] = true
    assert_raises(RuntimeError) { @audience.check! }
    @target['attributes']['publicLinkEnabled'] = false
    @target['attributes'].delete('hasAccessToAllBuilds')
    assert_raises(StandardError) { @audience.check! }
  end

  def test_app_without_a_default_group_still_checks_all_automatic_groups
    @groups.delete(@auto)
    @audience.check!
    @groups << {'id'=>AUTO, 'attributes'=>{'name'=>'Other internal group', 'isInternalGroup'=>true, 'hasAccessToAllBuilds'=>true}}
    assert_raises(RuntimeError) { @audience.check! }
  end

  def test_public_or_expired_binary_cannot_pass
    @assigned << @target
    @build['attributes']['expired'] = true
    assert_raises(RuntimeError) { @audience.check!(build: @build) }
    @build['attributes'].merge!('expired'=>false,'buildAudienceType'=>'APP_STORE_ELIGIBLE')
    assert_raises(RuntimeError) { @audience.check!(build: @build) }
  end

  def test_other_group_or_individual_blocks_readback
    @assigned << @target << {'id'=>'unexpected'}
    assert_raises(RuntimeError) { @audience.check!(build: @build) }
    @assigned.pop
    @individual << {'id'=>OWNER}
    assert_raises(RuntimeError) { @audience.check!(build: @build) }
  end

  def test_release_worker_uses_only_read_operations_after_processing
    notes = 'Synthetic notes'
    hash = Digest::SHA256.hexdigest(notes)
    item = {'notes'=>notes,'storeNotes'=>notes,'notesHash'=>hash,'storeNotesHash'=>hash,'version'=>'5.0.0','build'=>'1000.9.0'}
    manifest = {'train'=>'alpha','alphaIOSOnly'=>true,'internalAudiencePin'=>@pin,'surfaces'=>{'ios'=>item}}
    @client.gets["/v1/apps/#{APP}"] = {'data'=>{'attributes'=>{'bundleId'=>'com.justspeaktoit.ios.alpha'}}}
    params = URI.encode_www_form('filter[app]'=>APP,'filter[version]'=>item['build'],'filter[preReleaseVersion.version]'=>item['version'],'limit'=>20)
    @client.lists["/v1/builds?#{params}"] = [@build]
    delivery = AppleRelease::Delivery.new(client: @client, manifest: manifest, surface: 'ios')
    delivery.define_singleton_method(:receipt) { |status, _build, **extra| [status, extra.fetch(:distribution)] }
    delivery.stub(:internal_audience, @audience) do
      assert_equal ['processing','internal_only'], delivery.distribute(wait_seconds: 0)
      @assigned << @target
      assert_equal ['verified','internal_only'], delivery.distribute(wait_seconds: 0)
      @build['attributes']['version'] = '1000.9.1'
      assert_raises(RuntimeError) { delivery.distribute(wait_seconds: 0) }
      @build['attributes']['version'] = item['build']
      @target_members << {'id'=>AUTO}
      assert_raises(RuntimeError) { delivery.distribute(wait_seconds: 0) }
    end
  end
end
