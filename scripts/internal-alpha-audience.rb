# frozen_string_literal: true
require 'digest'

module AppleRelease
  # Only relationship identifiers are read. The manifest carries a digest so it
  # can pin the approved group and tester without publishing either identifier.
  class InternalAlphaAudience
    UUID = /\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/

    def initialize(client:, app:, pin:, env: ENV)
      @client, @app = client, app
      @group = env.fetch('IOS_INTERNAL_ALPHA_GROUP_ID', '').downcase
      @tester = env.fetch('IOS_INTERNAL_ALPHA_OWNER_TESTER_ID', '').downcase
      raise 'Configure the verified internal group and owner tester IDs' unless UUID.match?(@group) && UUID.match?(@tester)
      expected = Digest::SHA256.hexdigest([@group, @tester].join("\n"))
      raise 'Internal Alpha audience differs from the frozen target' unless expected == pin
    end

    def check!(build: nil)
      groups = @client.list("/v1/apps/#{@app}/betaGroups?limit=200")
      automatic = []
      target_found = false
      default_groups = 0
      groups.each do |group|
        attrs = group.fetch('attributes')
        internal = attrs.fetch('isInternalGroup')
        next if internal == false
        raise 'Incomplete internal group information' unless internal == true
        id = group.fetch('id').downcase
        all_builds = attrs.fetch('hasAccessToAllBuilds')
        raise 'Unknown automatic distribution setting' unless [true, false].include?(all_builds)
        # Apple's default group receives eligible builds regardless of manual assignments.
        if attrs['name'] == 'App Store Connect Users'
          default_groups += 1
          all_builds = true
        end
        if id == @group
          raise 'Target must require manual assignment' if all_builds
          raise 'Target has a public link' if attrs['publicLinkEnabled'] || attrs['publicLink']
          raise 'Target must contain exactly the verified owner' unless testers(id) == [@tester]
          target_found = true
        elsif all_builds
          raise 'An automatic group would receive this build before manual assignment' unless testers(id).empty?
          automatic << id
        end
      end
      raise 'Apple default tester group could not be verified' unless default_groups == 1
      raise 'Target is not an internal group of this app' unless target_found
      return unless build

      attrs = build.fetch('attributes')
      raise 'Expected a valid, unexpired internal-only build' unless attrs['buildAudienceType'] == 'INTERNAL_ONLY' &&
        attrs['processingState'] == 'VALID' && attrs['expired'] == false
      id = build.fetch('id')
      individual = @client.list("/v1/builds/#{id}/relationships/individualTesters?limit=200")
      raise 'Build has an individual tester assignment' unless individual.empty?
      assigned = @client.list("/v1/betaGroups?filter%5Bbuilds%5D=#{id}&limit=200").map { |g| g.fetch('id').downcase }
      raise 'Build has an unexpected group assignment' unless (assigned - automatic - [@group]).empty?
      return false unless assigned.include?(@group)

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
