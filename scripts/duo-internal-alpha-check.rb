# frozen_string_literal: true

require_relative 'ios-internal-alpha'

def check_duo_internal_alpha
  client = AppleRelease::Client.new
  app = JSON.parse(File.read('Config/ReleasePipeline.json')).fetch('apple').fetch('alpha').fetch('ios')
  expected = JSON.parse(File.read('Sources/SpeakCore/Resources/ReleaseTrains.json')).fetch('alpha').fetch('iosBundleIdentifier')
  abort 'Apple app record failed the Alpha identity check' unless client.get("/v1/apps/#{app}").dig('data', 'attributes', 'bundleId') == expected

  groups = client.list("/v1/apps/#{app}/betaGroups?limit=200")
  internal = groups.select { |group| group.dig('attributes', 'isInternalGroup') == true }
  flags = internal.map { |group| group.dig('attributes', 'hasAccessToAllBuilds') }
  puts "Apple reports #{internal.length} internal group(s), #{flags.count(true)} automatic and #{flags.count(nil)} unknown."
  abort 'No eligible existing group; no access changes were made' if internal.empty?

  users = client.list('/v1/users?filter%5Broles%5D=ACCOUNT_HOLDER&limit=50')
  owners = users.select do |item|
    attrs = item.fetch('attributes')
    attrs['lastName'].to_s.casecmp('Mitchelmore').zero? && attrs['firstName'].to_s.match?(/\AChris(?:topher)?\z/i)
  end
  abort 'Could not verify a unique matching Account Holder' unless owners.length == 1

  address = owners.first.dig('attributes', 'username').to_s.downcase
  abort 'Apple did not return an Account Holder sign-in address' if address.empty?

  owner_only = internal.map do |group|
    testers = client.list("/v1/betaGroups/#{group.fetch('id')}/betaTesters?limit=200")
    found = testers.find { |tester| tester.dig('attributes', 'email').to_s.downcase == address }
    puts "Internal group has #{testers.length} tester(s); verified Account Holder member: #{!found.nil?}."
    [group.fetch('id'), found.fetch('id')] if testers.length == 1 && found
  end.compact
  abort 'Could not verify a unique existing owner-only internal group' unless owner_only.length == 1

  abort 'Another group can auto-distribute or group settings are unknown' unless internal.all? do |group|
    flag = group.dig('attributes', 'hasAccessToAllBuilds')
    flag == false || (flag == true && group['id'] == owner_only.first.first)
  end
  group, tester = owner_only.first
  abort 'Apple returned an unexpected group or tester ID format' unless [group, tester].all? do |id|
    id.match?(IOSInternalAlpha::UUID)
  end
  if ENV['DUO_READBACK'] == '1'
    return read_duo_internal_build(client, app, groups, group)
  end
  if ENV['DUO_VERSION'] && ENV['DUO_BUILD']
    IOSInternalAlpha::AppleGate.new(client: client, app: app, bundle: expected, group: group, tester: tester,
      version: ENV.fetch('DUO_VERSION'), build: ENV.fetch('DUO_BUILD')).check_unused!
    puts 'Verified the internal version and build number are unused.'
  end
  if ARGV.first
    File.open(ARGV.fetch(0), File::WRONLY | File::CREAT | File::EXCL, 0o600) { |file| file.puts(owner_only.first) }
  end
  puts 'Verified one existing owner-only internal group. No Apple records were written.'
end

def read_duo_internal_build(client, app, groups, chosen)
  version, build = ENV.values_at('DUO_VERSION', 'DUO_BUILD')
  query = URI.encode_www_form('filter[app]' => app, 'filter[version]' => build,
    'filter[preReleaseVersion.version]' => version, 'limit' => 20)
  matches = client.list("/v1/builds?#{query}")
  abort "Expected one existing build, Apple reports #{matches.length}" unless matches.length == 1

  item = matches.first
  id = item.fetch('id')
  attrs = item.fetch('attributes')
  puts JSON.generate(appleBuildID: id, version: version, build: build,
    processingState: attrs['processingState'], buildAudienceType: attrs['buildAudienceType'], expired: attrs['expired'])
  abort 'Apple must report a valid, internal-only and unexpired build' unless
    attrs.values_at('processingState', 'buildAudienceType', 'expired') == ['VALID', 'INTERNAL_ONLY', false]

  detail = client.get("/v1/builds/#{id}/buildBetaDetail").dig('data', 'attributes')
  puts JSON.generate(internalBuildState: detail.fetch('internalBuildState'))
  assigned = groups.select do |candidate|
    client.list("/v1/betaGroups/#{candidate.fetch('id')}/builds?limit=200").any? { |entry| entry['id'] == id }
  end
  puts JSON.generate(assignedGroupCount: assigned.length, assignedToIntendedGroup: assigned.any? { |g| g['id'] == chosen })
  abort 'The existing build is not assigned solely to the intended group' unless assigned.map { |g| g['id'] } == [chosen]
  abort 'Apple has yet to start internal testing' unless detail.fetch('internalBuildState') == 'IN_BETA_TESTING'
  puts 'Verified this existing build is active for the sole internal tester.'
end

begin
  check_duo_internal_alpha
rescue IOSProfileBootstrap::ApiError, AppleRelease::CredentialError, KeyError, OpenSSL::PKey::PKeyError
  abort 'Could not read App Store Connect using the existing release credentials'
end
