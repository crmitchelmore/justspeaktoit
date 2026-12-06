# frozen_string_literal: true
require 'digest'

module AppleRelease
  # Match Apple’s Account Holder and tester inside the worker. Only their audience
  # fingerprint is needed outside it.
  class InternalAlphaAudience
    UUID = /\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/

    OWNER_APP = '6810300888'
    OWNER_BUNDLE = 'com.justspeaktoit.ios.alpha'
    OWNER_PREFIX = 'owner-auto.'
    PIN = /\A(?:owner-auto\.)?[0-9a-f]{64}\z/

    # This opt-in uses Apple's identities inside the worker. Only a domain-separated
    # fingerprint leaves the process. The manual protocol continues to use its own pins.
    def self.automatic_owner(client:, app:)
      raise 'Unexpected owner Alpha app' unless app == OWNER_APP &&
        client.get("/v1/apps/#{app}").dig('data', 'attributes', 'bundleId') == OWNER_BUNDLE
      groups = client.list("/v1/apps/#{app}/betaGroups?limit=200").select do |group|
        internal = group.fetch('attributes').fetch('isInternalGroup')
        raise 'Unknown group access' unless [true, false].include?(internal)
        internal
      end
      # This app has exactly one internal group. Any new group, including Apple's
      # default all-builds group, requires a new review of the audience.
      raise 'Expected exactly one internal group' unless groups.length == 1
      group = groups.first
      attrs = group.fetch('attributes')
      raise 'Expected a private automatic internal group' unless attrs.fetch('hasAccessToAllBuilds') == true &&
        !attrs['publicLinkEnabled'] && attrs['publicLink'].nil?
      group_id = group.fetch('id')
      raise 'Unexpected internal group ID' unless UUID.match?(group_id)
      address = owner_address(client)
      members = client.list("/v1/betaGroups/#{group_id}/betaTesters?limit=200")
      raise 'Expected one internal tester' unless members.length == 1
      tester = members.first
      raise 'Tester is not the Account Holder' unless address.casecmp?(tester.fetch('attributes').fetch('email'))
      tester_id = tester.fetch('id')
      raise 'Unexpected tester ID' unless UUID.match?(tester_id)
      [group_id, tester_id, OWNER_PREFIX + Digest::SHA256.hexdigest([OWNER_BUNDLE, app, group_id, tester_id].join("\n"))]
    rescue IOSProfileBootstrap::ApiError, KeyError, TypeError, NoMethodError
      raise 'Incomplete Apple owner audience information', cause: nil
    end

    def self.owner_address(client)
      users = client.list('/v1/users?filter%5Broles%5D=ACCOUNT_HOLDER&limit=50')
      raise 'Expected one Account Holder' unless users.length == 1
      user = users.first.fetch('attributes')
      raise 'Account Holder identity differs' unless user.fetch('roles').include?('ACCOUNT_HOLDER') &&
        user.fetch('lastName').casecmp?('Mitchelmore') && /\AChris(?:topher)?\z/i.match?(user.fetch('firstName'))
      address = user.fetch('username')
      raise 'Missing Account Holder address' unless address.is_a?(String) && !address.strip.empty?
      address
    end

    # Resolve the existing manual pin from Apple rather than provisioning new
    # credentials or publishing either UUID in a workflow input.
    def self.manual_owner(client:, app:, pin:)
      address = owner_address(client)
      matches = client.list("/v1/apps/#{app}/betaGroups?limit=200").map do |group|
        next unless group.fetch('attributes').fetch('isInternalGroup') == true
        id = group.fetch('id')
        raise 'Unexpected internal group ID' unless UUID.match?(id)
        members = client.list("/v1/betaGroups/#{id}/betaTesters?limit=200")
        next unless members.length == 1
        tester = members.first
        tester_id = tester.fetch('id')
        next unless UUID.match?(tester_id) && address.casecmp?(tester.fetch('attributes').fetch('email'))
        [id, tester_id] if Digest::SHA256.hexdigest([id, tester_id].join("\n")) == pin
      end.compact
      raise 'Manual owner audience differs from the frozen target' unless matches.length == 1
      matches.first
    rescue IOSProfileBootstrap::ApiError, KeyError, TypeError, NoMethodError
      raise 'Incomplete Apple manual audience information', cause: nil
    end

    def initialize(client:, app:, pin:)
      @client, @app = client, app
      if pin.to_s.start_with?(OWNER_PREFIX)
        @group, @tester, expected = self.class.automatic_owner(client: client, app: app)
        raise 'Automatic owner audience differs from the frozen target' unless pin == expected
        @automatic_owner = true
        return
      end
      @group, @tester = self.class.manual_owner(client: client, app: app, pin: pin)
    end

    def check!(build: nil)
      groups = @client.list("/v1/apps/#{@app}/betaGroups?limit=200")
      target_found = false
      groups.each do |group|
        attrs = group.fetch('attributes')
        internal = attrs.fetch('isInternalGroup')
        next if internal == false
        raise 'Incomplete internal group information' unless internal == true
        id = group.fetch('id').downcase
        all_builds = attrs.fetch('hasAccessToAllBuilds')
        raise 'Unknown automatic distribution setting' unless [true, false].include?(all_builds)
        expected_auto = @automatic_owner == true && id == @group
        raise 'Unexpected automatic distribution setting' unless all_builds == expected_auto
        raise 'Unexpected additional internal group' if @automatic_owner && id != @group
        # Apple's default group may confer access even when the flag is false.
        if attrs['name'] == 'App Store Connect Users' && !expected_auto
          raise 'Apple default group would deliver before manual assignment' unless testers(id).empty?
        end
        if id == @group
          raise 'Target has a public link' if attrs['publicLinkEnabled'] || attrs['publicLink']
          raise 'Target must contain exactly the verified owner' unless testers(id) == [@tester]
          target_found = true
        end
      end
      raise 'Target is not an internal group of this app' unless target_found
      return unless build

      attrs = build.fetch('attributes')
      raise 'Expected a valid, unexpired internal-only build' unless attrs['buildAudienceType'] == 'INTERNAL_ONLY' &&
        attrs['processingState'] == 'VALID' && attrs['expired'] == false
      id = build.fetch('id')
      individual = @client.list("/v1/builds/#{id}/relationships/individualTesters?limit=200")
      raise 'Build has an individual tester assignment' unless individual.empty?
      assigned = @client.list("/v1/betaGroups?filter%5Bbuilds%5D=#{id}&limit=200").map { |g| g.fetch('id').downcase }
      return false if assigned.empty?
      raise 'Build must be assigned exclusively to the pinned group' unless assigned == [@group]

      state = @client.get("/v1/builds/#{id}/buildBetaDetail").dig('data', 'attributes', 'internalBuildState')
      state == 'IN_BETA_TESTING'
    rescue IOSProfileBootstrap::ApiError, KeyError
      raise 'Apple did not return complete private audience information', cause: nil
    end

    private

    def testers(group)
      @client.list("/v1/betaGroups/#{group}/relationships/betaTesters?limit=200").map { |t| t.fetch('id').downcase }
    end
  end
end
